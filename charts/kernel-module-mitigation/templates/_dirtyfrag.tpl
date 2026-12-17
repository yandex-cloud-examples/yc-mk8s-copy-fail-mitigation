{{- define "mitigations.dirtyfrag.config" -}}
{{ include "mitigations.writeConfig" (dict "file" "dirtyfrag" "modules" (list "algif_aead" "esp4" "esp6" "rxrpc")) }}
{{- end }}

{{- define "mitigations.dirtyfrag.apply" -}}
- name: apply-dirtyfrag
  image: {{ include "kernel-module-mitigation.image" . | quote }}
  command:
  - /bin/bash
  - -c
  - |
    set -e
    {{- include "mitigations.reportModules" "algif_aead|esp4|esp6|rxrpc" | nindent 4 }}
    FORCE_APPLY="{{ .Values.kernelModules.dirtyfragFix.forceApply }}"

    echo "========================================="
    echo "Dirtyfrag CVE fix for Yandex Managed K8s"
    echo "Node: $(cat /host/etc/hostname 2>/dev/null || hostname)"
    echo "Date: $(date)"
    echo "========================================="

    echo ""
    echo "Step 1: Checking if Cilium is present..."
    CILIUM_INSTALLED=false
    if nsenter -t 1 -m -u -i -n -p -- sh -c 'pgrep cilium-agent' > /dev/null 2>&1; then
      CILIUM_INSTALLED=true
      echo "Cilium detected on this node"
    else
      echo "Cilium not detected"
    fi

    echo ""
    echo "Step 2: Checking Cilium IPSec encryption..."
    CILIUM_IPSEC=false
    if [ "$CILIUM_INSTALLED" = "true" ]; then
      CILIUM_PID=$(nsenter -t 1 -m -u -i -n -p -- sh -c 'pgrep cilium-agent' 2>/dev/null || true)
      if [ -n "$CILIUM_PID" ]; then
        # Check process args for IPSec encryption (WireGuard does not use esp4/esp6)
        if nsenter -t 1 -m -- sh -c "cat /proc/${CILIUM_PID}/cmdline 2>/dev/null | tr '\0' '\n' | grep -qi 'enable-ipsec\|ipsec'"; then
          CILIUM_IPSEC=true
          echo "Cilium IPSec encryption detected — esp4/esp6 removal would break traffic"
        else
          echo "Cilium present but IPSec not detected (WireGuard or no encryption — safe to proceed)"
        fi
      fi
    fi

    echo ""
    echo "Step 3: Checking modules state before fix..."
    for mod in algif_aead esp4 esp6 rxrpc; do
      if chroot /host lsmod 2>/dev/null | grep -q "^${mod} "; then
        echo "  [LOADED]   ${mod}"
      else
        echo "  [UNLOADED] ${mod}"
      fi
    done

    echo "Step 4: Applying dirtyfrag fix..."
    mkdir -p /host/etc/modprobe.d
    {{ include "mitigations.dirtyfrag.config" . }}
    echo "Created /etc/modprobe.d/dirtyfrag.conf"

    for mod in algif_aead esp4 esp6 rxrpc; do
      if [ "$CILIUM_IPSEC" = "true" ] && [ "$mod" = "esp4" -o "$mod" = "esp6" ] && [ "$FORCE_APPLY" != "true" ]; then
        echo "  Skipping ${mod} (Cilium IPSec active — set forceApply=true to override)"
        continue
      fi
      if ! modules=$(chroot /host lsmod); then
        echo "WARNING: could not read module state, skipping rmmod for ${mod}" >&2
        continue
      fi
      if ! grep -q "^${mod} " <<< "$modules"; then
        continue
      fi
      chroot /host rmmod "${mod}" \
        && echo "  ${mod} unloaded" \
        || echo "  rmmod ${mod} failed (exit $?), continuing with verification"
    done

    {{- if .Values.kernelModules.dirtyfragFix.dropCaches }}
    echo 3 | nsenter -t 1 -m -- tee /proc/sys/vm/drop_caches > /dev/null
    echo "Dropped caches"
    {{- end }}

    echo ""
    echo "Step 5: Validating modules state after fix..."
    FAILED=false
    for mod in algif_aead esp4 esp6 rxrpc; do
      if chroot /host lsmod 2>/dev/null | grep -q "^${mod} "; then
        echo "  [STILL LOADED] ${mod} — WARNING: module could not be unloaded"
        FAILED=true
      else
        echo "  [UNLOADED] ${mod} ✓"
      fi
    done

    echo ""
    if [ "$FAILED" = "true" ]; then
      echo "WARNING: some modules are still loaded, but modprobe.d config is in place — they will be blocked on next load"
    fi

    echo "========================================="
    echo "Dirtyfrag configuration applied"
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

{{- define "mitigations.dirtyfrag.monitor" -}}
- name: monitor-dirtyfrag
  image: {{ include "kernel-module-mitigation.image" . | quote }}
  command:
  - /bin/bash
  - -c
  - |
    echo "Dirtyfrag fix monitoring started on node: $(cat /host/etc/hostname 2>/dev/null || hostname)"

    while true; do
      sleep {{ .Values.common.monitorIntervalSeconds }}

      if [ ! -f /host/etc/modprobe.d/dirtyfrag.conf ]; then
        echo "[$(date)] WARNING: dirtyfrag.conf missing, reapplying..."
        mkdir -p /host/etc/modprobe.d
        {{ include "mitigations.dirtyfrag.config" . }}
        echo "[$(date)] Configuration restored"
      fi
    done
{{ include "mitigations.readiness" (dict "root" . "modules" "algif_aead esp4 esp6 rxrpc" "config" "dirtyfrag" "dirtywrap" false) | indent 2 }}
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
