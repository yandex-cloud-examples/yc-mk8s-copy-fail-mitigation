{{- define "mitigations.algif.config" -}}
{{ include "mitigations.writeConfig" (dict "file" "disable-algif" "modules" (list "algif_aead")) }}
{{- end }}

{{- define "mitigations.algif.apply" -}}
- name: apply-algif
  image: {{ include "kernel-module-mitigation.image" . | quote }}
  command:
  - /bin/bash
  - -c
  - |
    set -e
    {{- include "mitigations.reportModules" "algif_aead" | nindent 4 }}

    echo "========================================="
    echo "CVE-2026-31431 Fix for Yandex Managed K8s"
    echo "Node: $(cat /host/etc/hostname 2>/dev/null || hostname)"
    echo "Date: $(date)"
    echo "========================================="

    echo ""
    echo "Step 1: Checking vulnerability before fix..."
    if nsenter -t 1 -m -u -i -n -p -- python3 -c 'import socket; s = socket.socket(socket.AF_ALG, socket.SOCK_SEQPACKET, 0); s.bind(("aead","authencesn(hmac(sha256),cbc(aes))"))' 2>/dev/null; then
      echo "❌ System is VULNERABLE - AF_ALG AEAD interface is accessible"
    else
      echo "✓ AF_ALG AEAD interface is not accessible"
    fi

    echo ""
    echo "Step 2: Creating modprobe configuration..."
    # Create modprobe.d directory if it doesn't exist
    mkdir -p /host/etc/modprobe.d

    # Disable algif_aead module
    {{ include "mitigations.algif.config" . }}
    echo "✓ Created /etc/modprobe.d/disable-algif.conf"

    echo ""
    echo "Step 3: Unloading algif_aead module if loaded..."
    if modules=$(chroot /host lsmod); then
      if grep -q '^algif_aead ' <<< "$modules"; then
        echo "  [LOADED]   algif_aead"
        chroot /host rmmod algif_aead \
          && echo "✓ Module unloaded successfully" \
          || echo "rmmod algif_aead failed (exit $?), continuing with verification"
      else
        echo "  [UNLOADED] algif_aead"
      fi
    else
      echo "WARNING: could not read module state, skipping rmmod for algif_aead" >&2
    fi

    echo ""
    echo "Step 4: Verifying the fix..."
    if [ -f /host/etc/modprobe.d/disable-algif.conf ]; then
      echo "✓ Configuration file exists:"
      cat /host/etc/modprobe.d/disable-algif.conf
    else
      echo "✗ ERROR: Fix verification failed - configuration file not found"
      exit 1
    fi

    echo ""
    echo "Step 5: Verifying AF_ALG mitigation..."
    if nsenter -t 1 -m -u -i -n -p -- python3 -c 'import socket; s = socket.socket(socket.AF_ALG, socket.SOCK_SEQPACKET, 0); s.bind(("aead","authencesn(hmac(sha256),cbc(aes))"))' 2>/dev/null; then
      echo "ERROR: AF_ALG AEAD is still accessible. Continuing so other mitigations can run. monitor-algif retries unloading hourly." >&2
      exit 0
    else
      echo "✓ AF_ALG AEAD interface is properly blocked"
    fi

    echo ""
    echo "========================================="
    echo "✓ CVE-2026-31431 fix applied successfully"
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

{{- define "mitigations.algif.monitor" -}}
- name: monitor-algif
  image: {{ include "kernel-module-mitigation.image" . | quote }}
  command:
  - /bin/bash
  - -c
  - |
    echo "CVE-2026-31431 fix monitoring started on node: $(cat /host/etc/hostname 2>/dev/null || hostname)"
    echo "Monitoring interval: 1 hour"

    # Keep the pod running and monitor the fix
    while true; do
      sleep {{ .Values.common.monitorIntervalSeconds }}

      # Check if configuration file still exists
      if [ ! -f /host/etc/modprobe.d/disable-algif.conf ]; then
        echo "[$(date)] WARNING: Fix configuration missing on $(cat /host/etc/hostname), reapplying..."
        mkdir -p /host/etc/modprobe.d
        {{ include "mitigations.algif.config" . }}
        echo "[$(date)] Configuration restored"
      fi

      # Check if module is loaded (should not be)
      if chroot /host lsmod | grep -q '^algif_aead '; then
        echo "[$(date)] WARNING: algif_aead module is loaded on $(cat /host/etc/hostname), attempting to unload..."
        chroot /host rmmod algif_aead || echo "[$(date)] Could not unload module"
      fi
    done
{{ include "mitigations.readiness" (dict "root" . "modules" "algif_aead" "config" "disable-algif" "dirtywrap" false) | indent 2 }}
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
