# Kernel Module Mitigation for Yandex Managed Kubernetes

Автоматическое применение митигаций уязвимостей ядра Linux на worker-нодах Yandex Managed Kubernetes. Helm chart устанавливает один DaemonSet для Copy Fail, Dirty Frag и Dirty Wrap; митигацию SCTPhantom можно включить отдельно.

Установка и обновление выполняются через Helm.

Митигация блокирует загрузку соответствующих модулей ядра и пытается выгрузить уже загруженные. Окончательное исправление — установка обновлённого ядра.

Если у вас уже установлен `cve-2026-31431-fix` из YAML-манифеста, начните с раздела [Переход со старого DaemonSet на Helm chart](#переход-со-старого-daemonset-на-helm-chart).

## Описание уязвимостей

| Уязвимость | CVE | Затронутые модули | Митигация по умолчанию |
| --- | --- | --- | --- |
| Copy Fail | [CVE-2026-31431](https://nvd.nist.gov/vuln/detail/CVE-2026-31431) | `algif_aead` | Включена |
| Dirty Frag | [CVE-2026-43284](https://nvd.nist.gov/vuln/detail/CVE-2026-43284), [CVE-2026-43500](https://nvd.nist.gov/vuln/detail/CVE-2026-43500) | `esp4`, `esp6`, `rxrpc` | Включена |
| Dirty Wrap | [CVE-2026-145930](https://ubuntu.com/security/CVE-2026-145930) | `tls` | Включена |
| SCTPhantom | [CVE-2026-64564](https://nvd.nist.gov/vuln/detail/CVE-2026-64564) | `sctp`, `sctp_diag` | Выключена |

### Copy Fail

Локальное повышение привилегий через криптографический интерфейс `AF_ALG`. Митигация отключает модуль `algif_aead`.

### Dirty Frag

Уязвимости в подсистемах `xfrm-ESP` и `RxRPC` позволяют непривилегированному локальному процессу изменять страницы файлового кэша и повышать привилегии. Общий page cache делает эту проблему значимой и для изоляции контейнеров.

Митигация отключает `esp4`, `esp6` и `rxrpc`, а также сохраняет блокировку `algif_aead` для Copy Fail. Поэтому отключение только `algifAeadFix` не снимает блокировку `algif_aead`, пока включён `dirtyfragFix`.

Подробнее: [Dirty Frag](https://github.com/V4bel/dirtyfrag), [Copy Fail 2](https://github.com/0xdeadbeefnetwork/Copy_Fail2-Electric_Boogaloo), [oss-security](https://www.openwall.com/lists/oss-security/2026/05/07/8).

### Dirty Wrap

Ошибка в передающем пути kTLS позволяет записать данные в страницу файлового кэша, переданную для чтения, и может привести к локальному повышению привилегий. Митигация отключает модуль `tls`.

Перед изменением конфигурации DaemonSet проверяет, можно ли выгрузить модуль: kTLS не должен быть встроен в ядро, `tls` не должен иметь активных ссылок или зависимых модулей. При загруженном `bonding` применение по умолчанию также пропускается. Если состояние невозможно определить, митигация не применяется.

## Что делает этот фикс

DaemonSet на каждой выбранной ноде:

1. **Проверяет состояние модулей** и условия применения включённых митигаций.
2. **Создаёт конфигурацию modprobe** с правилами `install <module> /bin/false`.
3. **Выгружает модули** обычным `rmmod`, без принудительной выгрузки.
4. **Проверяет результат**: конфигурационные правила, отсутствие целевых модулей и эффективный запрет их загрузки.
5. **Мониторит состояние** с интервалом один час по умолчанию. Dirty Wrap повторяет проверку и применение после освобождения модуля; Copy Fail повторяет выгрузку `algif_aead`. Мониторы Dirty Frag и SCTP восстанавливают отсутствующие конфиги.

Каждая митигация имеет собственные init- и monitor-контейнеры. Если один профиль не удалось применить, остальные могут выполниться, но Pod не станет Ready до успешной проверки всех включённых профилей.

## Перед установкой

Нужны Helm 3, настроенный `kubectl` и Linux-ноды с `lsmod`, `modinfo`, `modprobe`, `rmmod`. Для проверки интерфейса AF_ALG на хосте используется `python3`. Namespace должен разрешать privileged-контейнеры и hostPath.

Учитывайте используемые приложения и сетевые функции:

- **OpenSSL и kTLS.** Активные TLS-соединения могут удерживать ссылки на `tls`. В этом случае Dirty Wrap пропускает применение и повторяет попытку позже. Проверки текущего состояния не гарантируют совместимость будущих приложений, которым kTLS обязателен. Для таких нагрузок используйте обновлённое ядро вместо отключения модуля.
- **IPsec.** Отключение `esp4`/`esp6` несовместимо с IPsec, включая Cilium IPsec. Проверка аргументов `cilium-agent` не покрывает все способы конфигурации; даже при пропуске выгрузки профиль записывает запрет будущей загрузки. На нодах с IPsec отключите `kernelModules.dirtyfragFix.enabled` и обновите ядро.
- **Bonding и сетевые драйверы.** Dirty Wrap по умолчанию пропускается при загруженном `bonding`; зависимые от `tls` модули также блокируют применение. Не включайте `forceApply` без проверки сетевых зависимостей: выгрузка bonding может оборвать связь.
- **Встроенные модули.** Их нельзя отключить таким способом; необходимо исправленное ядро.

Отключение профиля не устраняет уязвимость и не отменяет уже внесённые изменения на хосте. Сначала установите chart на одной ноде, проверьте приложения и затем расширяйте охват.

## Быстрый старт

### 1. Скачать репозиторий

```bash
git clone https://github.com/yandex-cloud-examples/yc-mk8s-copy-fail-mitigation.git
cd yc-mk8s-copy-fail-mitigation
```

Chart находится в каталоге `charts/kernel-module-mitigation`.

### 2. Выбрать ноду для первого запуска

```bash
kubectl config current-context
kubectl get nodes -L kubernetes.io/hostname
```

Создайте `canary-values.yaml`, заменив `YOUR_WORKER_HOSTNAME` значением label `kubernetes.io/hostname` выбранной ноды:

```yaml
common:
  nodeSelector:
    kubernetes.io/os: linux
    kubernetes.io/hostname: YOUR_WORKER_HOSTNAME
```

### 3. Установить Helm chart

```bash
helm upgrade --install kernel-modules ./charts/kernel-module-mitigation \
  --namespace kube-system -f canary-values.yaml --wait --timeout 5m
```

Имя Helm release — `kernel-modules`, имя нового DaemonSet — `kernel-modules-kernel-module-mitigation`. Dirty Wrap применяется автоматически, без отдельного ручного разрешения в values.

Если команда завершилась по таймауту, проверьте состояние Pod и логи. Например, занятый `tls` не будет выгружен, пока не освободятся ссылки. Не повторяйте установку с `forceApply` только для получения Ready.

### 4. Проверить статус применения

```bash
kubectl get daemonset -n kube-system kernel-modules-kernel-module-mitigation
kubectl get pods -n kube-system -l app.kubernetes.io/instance=kernel-modules -o wide
kubectl rollout status daemonset/kernel-modules-kernel-module-mitigation \
  -n kube-system --timeout=5m
```

С настройками по умолчанию Pod должен иметь `3/3 Ready`. Это означает успешную текущую проверку трёх включённых митигаций.

### 5. Посмотреть логи

```bash
# Применение Dirty Wrap
kubectl logs -n kube-system -l app.kubernetes.io/instance=kernel-modules \
  -c apply-dirtywrap --prefix --tail=50

# Мониторинг и повторные попытки Dirty Wrap
kubectl logs -n kube-system -l app.kubernetes.io/instance=kernel-modules \
  -c monitor-dirtywrap --prefix --tail=50
```

Для остальных митигаций используйте `apply-algif` / `monitor-algif`, `apply-dirtyfrag` / `monitor-dirtyfrag` и, если включён SCTP, `apply-sctp` / `monitor-sctp`.

Init-контейнеры также сохраняют снимок состояния в `termination-log`:

```bash
kubectl get pods -n kube-system -l app.kubernetes.io/instance=kernel-modules \
  -o jsonpath='{range .items[*]}{.spec.nodeName}{"\n"}{range .status.initContainerStatuses[*]}{.name}{": "}{.state.terminated.message}{"\n"}{end}{end}'
```

`OK` означает, что при завершении init-контейнера целевые модули отсутствовали в списке загруженных. Строка вида `tls 2` показывает оставшийся модуль и число ссылок. `UNKNOWN` или отсутствующий отчёт не подтверждают применение. Для актуального состояния ориентируйтесь на readiness и логи monitor-контейнеров: init-отчёт со временем устаревает.

### 6. Применить на остальных worker-нодах

После проверки приложений подготовьте `production-values.yaml` с необходимыми настройками, убрав ограничение по hostname:

```yaml
common:
  nodeSelector:
    kubernetes.io/os: linux
```

```bash
helm upgrade kernel-modules ./charts/kernel-module-mitigation \
  --namespace kube-system --reset-values -f production-values.yaml \
  --wait --timeout 10m
```

`--reset-values` исключает сохранение старого hostname-selector; передавайте полный файл нужных настроек. При необходимости добавьте selector, ограничивающий установку worker-нодами вашей среды.

**Расширение selector создаёт Pod сразу на всех новых подходящих нодах.** `maxUnavailable: 1` ограничивает обновление существующих Pod, но не первичную установку. Для постепенного расширения используйте отдельный label группы нод и добавляйте ноды поэтапно.

## Проверка митигации вручную

Подключитесь к ноде по SSH. Для Dirty Wrap проверьте конфиг:

```bash
cat /etc/modprobe.d/dirtywrap.conf

# Помимо комментария должна быть строка:
# install tls /bin/false
```

Проверьте отсутствие целевых модулей и эффективное правило загрузки:

```bash
lsmod | grep -E '^(algif_aead|esp4|esp6|rxrpc|tls) '

# Для успешно применённых профилей соответствующих строк быть не должно.
modprobe --dry-run --verbose tls

# Последняя строка должна быть:
# install /bin/false
```

`--dry-run` не загружает модуль. Наличие файла само по себе недостаточно: загруженный или встроенный в ядро модуль может оставаться доступным. Доступность интерфейса тоже не определяет наличие исправлений в ядре — эти проверки относятся именно к митигации отключением модулей.

## Переход со старого DaemonSet на Helm chart

| | Старая установка | Новая установка |
| --- | --- | --- |
| Способ установки | YAML-манифест (устаревший способ) | Helm release `kernel-modules` |
| DaemonSet | `cve-2026-31431-fix` | `kernel-modules-kernel-module-mitigation` |
| Namespace в примерах | `kube-system` | `kube-system` |
| Dirty Wrap | Нет | Есть |

Новый chart создаёт отдельный ресурс. Переносить ownership старого DS в Helm или использовать `--take-ownership` не нужно.

### 1. Подготовить переход

Скачайте репозиторий и подготовьте `canary-values.yaml`, как в быстром старте. Сохраните сведения о старой установке:

```bash
kubectl config current-context
kubectl get pods -n kube-system -l app=cve-2026-31431-fix -o wide
kubectl get daemonset cve-2026-31431-fix -n kube-system -o yaml \
  > old-daemonset-backup.yaml
```

Используйте снимок `old-daemonset-backup.yaml`, чтобы перенести нужные настройки образа, ресурсов и размещения в values нового chart. Это снимок состояния старой установки, а не способ установки новой версии.

Если старый DS управляется GitOps, сначала остановите его автоматическое восстановление. Проверьте, что старые правила `/etc/modprobe.d/blacklist-lpe.conf` сохранились на покрытых нодах и соответствующие модули выгружены.

### 2. Удалить старый DaemonSet

```bash
kubectl delete daemonset cve-2026-31431-fix -n kube-system --wait=true
kubectl wait --for=delete pod -n kube-system \
  -l app=cve-2026-31431-fix --timeout=120s
```

**Не удаляйте host-конфиги и не загружайте модули обратно.** Удаление старого DS не отменяет уже выполненную выгрузку и оставляет правила modprobe на нодах. На время перехода мониторинга нет; новые ноды, в том числе созданные autoscaler, ещё не покрыты. Не растягивайте этот интервал.

### 3. Установить новый chart

```bash
helm upgrade --install kernel-modules ./charts/kernel-module-mitigation \
  --namespace kube-system -f canary-values.yaml --wait --timeout 5m
```

Проверьте readiness, логи и приложения по инструкции быстрого старта, затем расширьте охват через `production-values.yaml`. Сверьте список покрытых нод с прежней установкой.

Chart создаёт `disable-algif.conf`, `dirtyfrag.conf`, `dirtywrap.conf` и, при включённом SCTP, `disable-sctp.conf`. Старый `blacklist-lpe.conf` автоматически не удаляется. Его можно временно сохранить: совпадающие запреты могут сосуществовать. Удаляйте его вручную только после проверки, что новые правила покрывают все ранее блокировавшиеся модули на каждой ноде.

### Если переход не удался

Проверьте состояние Helm release и причину неготовности Pod:

```bash
helm status kernel-modules --namespace kube-system
kubectl get pods -n kube-system -l app.kubernetes.io/instance=kernel-modules -o wide
kubectl logs -n kube-system -l app.kubernetes.io/instance=kernel-modules \
  -c monitor-dirtywrap --prefix --tail=50
```

Если модуль занят, не обходите защитные проверки: дождитесь освобождения потребителей или обновите ядро. После исправления настроек повторите установку с тем же именем release:

```bash
helm upgrade --install kernel-modules ./charts/kernel-module-mitigation \
  --namespace kube-system -f canary-values.yaml --wait --timeout 5m
```

Для отката последующих обновлений Helm используйте `helm history` и `helm rollback` на выбранную успешную ревизию. При первой установке предыдущей Helm-ревизии нет. Откат Helm не удаляет host-конфиги и не включает выгруженные модули обратно; изменения хоста требуют отдельного решения после оценки состояния ядра и приложений.

## Настройки Helm chart

Полный файл настроек: [values.yaml](charts/kernel-module-mitigation/values.yaml).

| Параметр | По умолчанию | Назначение |
| --- | --- | --- |
| `kernelModules.algifAeadFix.enabled` | `true` | Copy Fail |
| `kernelModules.dirtyfragFix.enabled` | `true` | Dirty Frag и блокировка `algif_aead` |
| `kernelModules.dirtywrapFix.enabled` | `true` | Dirty Wrap с автоматическими проверками |
| `kernelModules.sctpFix.enabled` | `false` | SCTPhantom |
| `kernelModules.dirtyfragFix.forceApply` | `false` | Разрешить попытку выгрузки ESP при обнаруженном Cilium IPsec |
| `kernelModules.dirtywrapFix.forceApply` | `false` | Разрешить попытку выгрузки bonding; не обходит проверки refcount и holders у tls |
| `kernelModules.sctpFix.forceApply` | `false` | Попытаться выгрузить SCTP при ненулевом refcount, без `rmmod -f` |
| `kernelModules.dirtyfragFix.dropCaches` | `false` | Сбросить page cache при применении Dirty Frag |
| `kernelModules.initContainer.resources` | `{}` | Ресурсы init-контейнеров |
| `kernelModules.container.resources` | `{}` | Ресурсы monitor-контейнеров |
| `common.monitorIntervalSeconds` | `3600` | Интервал мониторинга в секундах |
| `common.nodeSelector` | Linux-ноды | Размещение DaemonSet |
| `common.maxUnavailable`, `common.minReadySeconds` | `1`, `10` | Параметры обновления DS |
| `common.priorityClassName`, `imagePullSecrets` | пусто | Настройки размещения и доступа к образу |
| `image.registry`, `image.repository`, `image.tag` | пусто, `ubuntu`, `22.04` | Образ контейнеров или ваш mirror |
| `fullnameOverride` | пусто | Переопределение имени ресурса; не меняйте после установки |

При изменении параметров используйте `helm upgrade` с вашим values-файлом. Отключение профиля не удаляет его конфиг с нод. Для Dirty Frag и SCTP монитор восстанавливает только отсутствующий файл: изменённый конфиг или повторно загруженный модуль требуют разбора причины и повторного применения. Readiness обнаруживает такие отклонения.

## Удаление фикса

```bash
helm uninstall kernel-modules --namespace kube-system
```

**Удаление release не удаляет конфиги с нод и не загружает модули обратно.** После установки исправленного ядра администратор может удалить соответствующие файлы на каждой ноде:

```text
/etc/modprobe.d/disable-algif.conf
/etc/modprobe.d/dirtyfrag.conf
/etc/modprobe.d/dirtywrap.conf
/etc/modprobe.d/disable-sctp.conf
```

Если использовался старый DS, также проверьте `blacklist-lpe.conf`. `helm rollback` откатывает Kubernetes-ресурсы, но не изменения на хостах.

## Технические детали

- **Ресурсы Kubernetes:** один DaemonSet, отдельная пара init/monitor-контейнеров на каждую включённую митигацию.
- **Образ:** `ubuntu:22.04` по умолчанию.
- **Права:** `hostPID: true`, `privileged: true`, доступ к корню хоста через `/host`.
- **Доступ к API:** не требуется, service account token не монтируется.
- **Размещение:** Linux-ноды; разрешены taints `NoSchedule` и `NoExecute`. Ограничьте selector нужными worker-нодами.
- **Readiness:** проверяется каждые 15 секунд для каждого monitor-контейнера.
- **Ресурсы CPU/RAM:** requests и limits по умолчанию не заданы; настройте их через values.

Устанавливайте только один release на ноду: файлы `/etc/modprobe.d` общие для всех namespace и release. Chart не изменяет initramfs; запрет modprobe не защищает от действий пользователя с root-доступом. Очистка page cache и отключение модулей не заменяют расследование возможной компрометации.

## Совместимость

- Yandex Managed Kubernetes с Linux worker-нодами.
- Helm 3 и Kubernetes 1.20+.
- Модульные ядра с поддержкой modprobe; необходимые команды хоста перечислены выше.

Перед массовой установкой проверьте выбранный образ нод и приложения на одной ноде. Если нужный модуль встроен в ядро или требуется приложениям, используйте обновлённое ядро.

## Лицензия

Apache License 2.0. См. [LICENSE](LICENSE).

## Поддержка

При возникновении проблем создайте issue в репозитории. Укажите версию chart, ОС и ядра, настройки включённых митигаций и логи соответствующих контейнеров. Не добавляйте токены и другие секреты.
