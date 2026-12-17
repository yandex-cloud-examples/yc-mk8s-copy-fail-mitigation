{{- define "kernel-module-mitigation.fullname" -}}
{{- default (printf "%s-kernel-module-mitigation" .Release.Name) .Values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- define "kernel-module-mitigation.selectorLabels" -}}
app.kubernetes.io/name: kernel-module-mitigation
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end -}}
{{- define "kernel-module-mitigation.labels" -}}
{{ include "kernel-module-mitigation.selectorLabels" . }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | quote }}
{{- end -}}

{{/* Reuse the same host configuration at startup and on missing-file recovery. */}}
{{- define "mitigations.writeConfig" -}}
printf '%s\n' '# Managed by kernel-module-mitigation. Do not edit manually.'{{ range .modules }} 'install {{ . }} /bin/false'{{ end }}{{ if .blacklist }}{{ range .modules }} 'blacklist {{ . }}'{{ end }}{{ end }} > /host/etc/modprobe.d/{{ .file }}.conf
{{- end }}

{{/* Snapshot remaining modules even on early exit. Reporting must not change the exit status. */}}
{{- define "mitigations.reportModules" -}}
report_modules() {
  local status=$? result
  if [ "$status" != 0 ]; then report_default=UNKNOWN; fi
  if ! result=$(set -o pipefail; chroot /host lsmod | awk '$1 ~ /^({{ . }})$/ {print $1, $3}'); then
    result=UNKNOWN
  fi
  printf '%s\n' "${result:-${report_default:-OK}}" > /dev/termination-log || echo "WARNING: cannot report module state" >&2
}
trap report_modules EXIT
{{- end }}

{{- define "kernel-module-mitigation.image" -}}
{{- if .Values.image.registry -}}{{ .Values.image.registry }}/{{- end -}}{{ .Values.image.repository }}:{{ .Values.image.tag }}
{{- end -}}
