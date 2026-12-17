{{- define "mitigations.sctp.config" -}}
{{ include "mitigations.writeConfig" (dict "file" "disable-sctp" "modules" (list "sctp" "sctp_diag") "blacklist" true) }}
{{- end }}

{{- define "mitigations.sctp.apply" -}}
- name: apply-sctp
  image: {{ include "kernel-module-mitigation.image" . | quote }}
  command:
  - /bin/bash
  - -c
  - |
    set -e
    {{- include "mitigations.reportModules" "sctp|sctp_diag" | nindent 4 }}
    FORCE_APPLY="{{ .Values.kernelModules.sctpFix.forceApply }}"

    echo "========================================="
    echo "SCTPhantom CVE-2026-64564 fix for Yandex Managed K8s"
    echo "Node: $(cat /host/etc/hostname 2>/dev/null || hostname)"
    echo "Date: $(date)"
    echo "========================================="

    echo ""
    echo "Step 1: Checking modules state before fix..."
    for mod in sctp_diag sctp; do
      LINE=$(chroot /host lsmod 2>/dev/null | awk -v m="^${mod} " '$0 ~ m {print}')
      if [ -n "$LINE" ]; then
        REFCOUNT=$(echo "$LINE" | awk '{print $3}')
        echo "  [LOADED]   ${mod} (refcount=${REFCOUNT})"
      else
        echo "  [UNLOADED] ${mod}"
      fi
    done

    echo ""
    echo "Step 2: Creating modprobe configuration..."
    mkdir -p /host/etc/modprobe.d
    {{ include "mitigations.sctp.config" . }}
    echo "Created /etc/modprobe.d/disable-sctp.conf"

    echo ""
    echo "Step 3: Unloading modules (sctp_diag first, then sctp)..."
    for mod in sctp_diag sctp; do
      LINE=$(chroot /host lsmod 2>/dev/null | awk -v m="^${mod} " '$0 ~ m {print}')
      if [ -z "$LINE" ]; then
        echo "  ${mod} was not loaded (OK)"
        continue
      fi
      REFCOUNT=$(echo "$LINE" | awk '{print $3}')
      if [ "${REFCOUNT}" != "0" ] && [ "$FORCE_APPLY" != "true" ]; then
        echo "  Skipping ${mod} — in use (refcount=${REFCOUNT}), set forceApply=true to override"
        continue
      fi
      chroot /host rmmod "${mod}" \
        && echo "  ${mod} unloaded" \
        || echo "  ${mod} could not be unloaded"
    done

    echo ""
    echo "Step 4: Validating modules state after fix..."
    if [ -f /host/etc/modprobe.d/disable-sctp.conf ]; then
      echo "✓ Configuration file exists:"
      cat /host/etc/modprobe.d/disable-sctp.conf
    else
      echo "✗ ERROR: Fix verification failed - configuration file not found"
      exit 1
    fi

    FAILED=false
    for mod in sctp sctp_diag; do
      if chroot /host lsmod 2>/dev/null | grep -q "^${mod} "; then
        echo "  [STILL LOADED] ${mod} — module remains loaded (in use or unload failed)"
        FAILED=true
      else
        echo "  [UNLOADED] ${mod} ✓"
      fi
    done

    if [ "$FAILED" = "true" ]; then
      echo ""
      echo "WARNING: some modules are still loaded, but modprobe.d config is in place — they are blocked from (re)loading"
    fi

    echo ""
    echo "========================================="
    echo "✓ SCTP module blacklist applied successfully"
    echo "========================================="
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

{{- define "mitigations.sctp.monitor" -}}
- name: monitor-sctp
  image: {{ include "kernel-module-mitigation.image" . | quote }}
  command:
  - /bin/bash
  - -c
  - |
    echo "SCTP fix monitoring started on node: $(cat /host/etc/hostname 2>/dev/null || hostname)"

    while true; do
      sleep {{ .Values.common.monitorIntervalSeconds }}

      if [ ! -f /host/etc/modprobe.d/disable-sctp.conf ]; then
        echo "[$(date)] WARNING: disable-sctp.conf missing on $(cat /host/etc/hostname 2>/dev/null || hostname), reapplying..."
        mkdir -p /host/etc/modprobe.d
        {{ include "mitigations.sctp.config" . }}
        echo "[$(date)] Configuration restored"
      fi
    done
{{ include "mitigations.readiness" (dict "root" . "modules" "sctp sctp_diag" "config" "disable-sctp" "dirtywrap" false) | indent 2 }}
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
