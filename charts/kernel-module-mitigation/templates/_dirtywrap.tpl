{{- define "mitigations.dirtywrap.reconcile" -}}
apply_mitigation() {
  can_apply || return 1
  mkdir -p /host/etc/modprobe.d || return 1
  {{ include "mitigations.dirtywrap.config" . }} || return 1
  echo "Created $config"

  for mod in bonding tls; do
    if grep -q "^${mod} " <<< "$modules"; then
      if chroot /host rmmod "$mod"; then
        echo "$mod unloaded"
      else
        echo "WARNING: could not unload $mod" >&2
      fi
    fi
  done
  if ! modules=$(chroot /host lsmod); then
    echo "WARNING: cannot verify module state" >&2
    return 1
  fi
  if grep -q '^tls ' <<< "$modules"; then
    echo "WARNING: tls is still loaded" >&2
    return 1
  fi
  echo "Dirty Wrap mitigation applied: tls is unloaded"
}
{{- end }}

{{- define "mitigations.dirtywrap.preflight" -}}
force_apply="{{ .Values.kernelModules.dirtywrapFix.forceApply }}"
config=/host/etc/modprobe.d/dirtywrap.conf

can_apply() {
  if ! modules=$(chroot /host lsmod); then
    echo "WARNING: cannot read module state, skipping Dirty Wrap" >&2
    return 1
  fi
  if [[ "$modules" != Module* ]]; then
    echo "WARNING: invalid module state, skipping Dirty Wrap" >&2
    return 1
  fi
  local filename refcount holder
  if ! filename=$(chroot /host modinfo -F filename tls); then
    echo "WARNING: cannot determine kTLS module type, skipping Dirty Wrap" >&2
    return 1
  fi
  awk '$1 == "bonding" || $1 == "tls" {print "[LOADED]", $1, "refcount=" $3}' <<< "$modules"
  if grep -q '^CONFIG_TLS=y$' "/host/boot/config-$(uname -r)" 2>/dev/null ||
     [ "$filename" = "(builtin)" ]; then
    echo "WARNING: kTLS is built in, check kernel patch level" >&2
    return 1
  fi
  if grep -q '^bonding ' <<< "$modules" && [ "$force_apply" != true ]; then
    echo "WARNING: bonding is loaded, skipping Dirty Wrap" >&2
    return 1
  fi
  if grep -q '^tls ' <<< "$modules"; then
    # Module references include kTLS sockets in every network namespace.
    refcount=$(awk '$1 == "tls" {print $3}' <<< "$modules")
    if [[ "$refcount" != 0 ]]; then
      echo "WARNING: tls has active references (refcount=$refcount), skipping Dirty Wrap" >&2
      return 1
    fi
    if [ ! -r /host/sys/module/tls/holders ] || [ ! -x /host/sys/module/tls/holders ]; then
      echo "WARNING: cannot inspect tls holders, skipping Dirty Wrap" >&2
      return 1
    fi
    for holder in /host/sys/module/tls/holders/*; do
      [ -e "$holder" ] || continue
      echo "WARNING: tls is required by ${holder##*/}, skipping Dirty Wrap" >&2
      return 1
    done
  fi
}
{{- end }}

{{- define "mitigations.dirtywrap.config" -}}
{{ include "mitigations.writeConfig" (dict "file" "dirtywrap" "modules" (list "tls")) }}
{{- end }}

{{- define "mitigations.dirtywrap.apply" -}}
- name: apply-dirtywrap
  image: {{ include "kernel-module-mitigation.image" . | quote }}
  command:
  - /bin/bash
  - -c
  - |
    set -e
    {{- include "mitigations.reportModules" "tls|bonding" | nindent 4 }}
    {{- include "mitigations.dirtywrap.preflight" . | nindent 4 }}
    {{- include "mitigations.dirtywrap.reconcile" . | nindent 4 }}

    echo "Dirty Wrap (CVE-2026-145930)"
    echo "Node: $(cat /host/etc/hostname 2>/dev/null || hostname)"
    echo "Date: $(date)"
    echo "Kernel: $(uname -r)"
    if ! apply_mitigation; then
      report_default=UNKNOWN
    fi
  securityContext:
    privileged: true
  volumeMounts:
  - name: host-root
    mountPath: /host
  {{- with .Values.kernelModules.initContainer.resources }}
  resources:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}

{{- define "mitigations.dirtywrap.monitor" -}}
- name: monitor-dirtywrap
  image: {{ include "kernel-module-mitigation.image" . | quote }}
  command:
  - /bin/bash
  - -c
  - |
    {{- include "mitigations.dirtywrap.preflight" . | nindent 4 }}
    {{- include "mitigations.dirtywrap.reconcile" . | nindent 4 }}

    while true; do
      apply_mitigation || echo "WARNING: Dirty Wrap mitigation is not applied; will retry" >&2
      sleep {{ .Values.common.monitorIntervalSeconds }}
    done
{{ include "mitigations.readiness" (dict "root" . "modules" "tls" "config" "dirtywrap" "dirtywrap" true) | indent 2 }}
  securityContext:
    privileged: true
  volumeMounts:
  - name: host-root
    mountPath: /host
  {{- with .Values.kernelModules.container.resources }}
  resources:
    {{- toYaml . | nindent 4 }}
  {{- end }}
{{- end }}
