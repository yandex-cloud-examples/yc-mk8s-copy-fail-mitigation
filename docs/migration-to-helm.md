# Переход со старого DaemonSet на Helm chart

Новый chart создаёт `kernel-modules-kernel-module-mitigation` при release `kernel-modules`. Старый DS `kube-system/cve-2026-31431-fix` удаляется отдельно. Selector нового DS отличается; Helm adoption и `--take-ownership` не нужны.

## 1. Подготовить переход

Проверьте контекст и снимите состояние старого DS:

```bash
kubectl config current-context
kubectl get ds cve-2026-31431-fix -n kube-system -o wide
kubectl get pods -n kube-system -l app=cve-2026-31431-fix -o wide
kubectl get ds cve-2026-31431-fix -n kube-system -o yaml > old-daemonset-backup.yaml
```

Если DS управляется GitOps, сначала остановите его восстановление в соответствующем источнике. Используйте `old-daemonset-backup.yaml` как справочник для переноса настроек образа, ресурсов и размещения в values Helm chart.

Убедитесь, что старый `/etc/modprobe.d/blacklist-lpe.conf` сохранился на всех покрытых нодах, а модули действительно выгружены. Один Ready у старого DS этого не доказывает. Сопоставьте исходный набор нод с будущим nodeSelector нового chart.

Прочитайте ограничения IPsec и OpenSSL/kTLS в [README](../README.md). Подготовьте `canary-values.yaml` с `common.nodeSelector`, ограниченным hostname одной ноды для первого запуска. Для общего перехода сохраните нужные nodeSelector и imagePullSecrets; chart допускает все taints NoSchedule/NoExecute.

## 2. Остановить старый контроллер

```bash
kubectl delete daemonset cve-2026-31431-fix -n kube-system --wait=true
kubectl wait --for=delete pod -n kube-system -l app=cve-2026-31431-fix --timeout=120s
```

Не удаляйте host-конфиги и не загружайте модули обратно. Удаление DS не снимает существующий запрет modprobe и не отменяет выгрузку модулей. На время перехода старые ноды сохраняют установленную митигацию, но мониторинга нет; новые ноды ещё не покрыты. Не растягивайте этот интервал и учтите autoscaling.

## 3. Проверить новый chart на канарейке

```bash
helm upgrade --install kernel-modules ./charts/kernel-module-mitigation \
  --namespace kube-system -f canary-values.yaml
kubectl get pods -n kube-system -l app.kubernetes.io/instance=kernel-modules -o wide
```

При отсутствии препятствий Dirty Wrap применяется автоматически. Проверьте логи всех профилей, отчёты init-контейнеров, readiness и работу приложений. Если tls занят, встроен в ядро или имеет зависимые модули, профиль пропускается, Pod остаётся неготовым; в логах указана причина. Монитор повторяет проверку и применение после освобождения модуля.
Если kTLS нужен приложениям, используйте исправленное ядро вместо выгрузки. Не выдавайте отключение профиля за устранение уязвимости.

Новый chart использует собственные `disable-algif.conf`, `dirtyfrag.conf`, `dirtywrap.conf` и опциональный `disable-sctp.conf` и не переписывает старый `blacklist-lpe.conf`. Совпадающие запреты могут временно сосуществовать. Старый файл можно удалить вручную после подтверждения полного покрытия старых модулей новым chart на каждой ноде; если настройки algifAeadFix и dirtyfragFix не покрывают все ранее блокировавшиеся модули, сначала определите, чем заменена их защита.

## 4. Расширить покрытие

Расширяйте selector поэтапно на выбранные группы нод, сохраняя проверенные настройки. При переходе от hostname к общему selector используйте `--reset-values` и полный файл настроек, чтобы старое ограничение не осталось в release:

```bash
helm upgrade kernel-modules ./charts/kernel-module-mitigation \
  --namespace kube-system --reset-values -f production-values.yaml --wait --timeout 10m
kubectl rollout status daemonset/kernel-modules-kernel-module-mitigation \
  -n kube-system --timeout=10m
kubectl get pods -n kube-system -l app.kubernetes.io/instance=kernel-modules -o wide
```

Сверьте ноды с исходным списком и проверьте `desiredNumberScheduled`, `numberReady` и логи. Изменение selector может одновременно создать Pod на всех новых нодах — `maxUnavailable` не ограничивает этот шаг. Проверьте сетевую доступность и создание новых соединений приложений после каждой группы.

## Если переход не удался

Сохраните логи и выясните причину неготовности. Проверьте состояние release:

```bash
helm status kernel-modules --namespace kube-system
kubectl get pods -n kube-system -l app.kubernetes.io/instance=kernel-modules -o wide
kubectl logs -n kube-system -l app.kubernetes.io/instance=kernel-modules \
  -c monitor-dirtywrap --prefix --tail=50
```

Для занятого модуля дождитесь освобождения потребителей либо установите исправленное ядро. Не обходите защитные проверки ради готовности Pod. После исправления настроек повторите установку с тем же release:

```bash
helm upgrade --install kernel-modules ./charts/kernel-module-mitigation \
  --namespace kube-system -f canary-values.yaml --wait --timeout 5m
```

Последующие обновления можно откатить на успешную Helm-ревизию через `helm history` и `helm rollback`. При первой установке предыдущей ревизии нет. Откат Helm не отменяет конфиги на хосте и не включает модули обратно: эти изменения выполняются отдельно после оценки состояния ядра и приложений.
