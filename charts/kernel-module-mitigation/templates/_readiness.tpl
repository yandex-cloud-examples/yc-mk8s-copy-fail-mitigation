{{/* Read-only verification of the enabled module mitigation. */}}
{{- define "mitigations.readiness" -}}
readinessProbe:
  exec:
    command:
    - /bin/bash
    - -c
    - |
      set -e -o pipefail
      {{- if .dirtywrap }}
      {{- include "mitigations.dirtywrap.preflight" .root | nindent 6 }}
      can_apply
      {{- end }}
      modules=$(chroot /host lsmod)
      for module in {{ .modules }}; do
        grep -qx "install $module /bin/false" /host/etc/modprobe.d/{{ .config }}.conf
        if grep -q "^${module} " <<< "$modules"; then
          echo "$module is still loaded"
          exit 1
        fi
        filename=$(chroot /host modinfo -F filename "$module")
        if [ "$filename" = '(builtin)' ]; then
          echo "$module is built in; verify kernel patch level"
          exit 1
        fi
        effective=$(chroot /host modprobe --dry-run --verbose "$module")
        tail -n 1 <<< "$effective" | grep -Eq '^install[[:blank:]]+/bin/false[[:blank:]]*$'
      done
  periodSeconds: 15
  timeoutSeconds: 10
  failureThreshold: 1
{{- end -}}
