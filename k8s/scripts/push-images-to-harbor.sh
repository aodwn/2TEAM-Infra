# scripts/push-images-to-harbor.sh
#!/bin/bash
set -e

# Kubespray가 Docker를 mask한 경우 unmask 후 시작 (TS-04)
if systemctl is-enabled docker 2>/dev/null | grep -q masked; then
  echo "[INFO] Docker가 masked 상태입니다. unmask 후 시작합니다."
  sudo systemctl unmask docker
  sudo systemctl start docker
fi

# Harbor IP는 환경변수로 주입 (ansible에서 HARBOR_IP로 전달)
# 예: HARBOR_IP=10.0.40.201 bash push-images-to-harbor.sh
HARBOR="${HARBOR_IP}/library"

IMAGES=(
  "hashicorp/vault:1.15.0"
  "hashicorp/vault-k8s:1.3.0"
  "quay.io/prometheus/prometheus:v2.47.0"
  "grafana/grafana:10.2.0"
  "quay.io/prometheus/alertmanager:v0.26.0"
  "quay.io/prometheus/node-exporter:v1.6.1"
  "registry.k8s.io/kube-state-metrics/kube-state-metrics:v2.10.0"
  "quay.io/argoproj/argocd:v2.9.0"
  "redis:7.0.11"
  "grafana/loki:2.9.2"
  "grafana/promtail:2.9.2"
  "quay.io/prometheus/blackbox-exporter:v0.24.0"
  "rancher/local-path-provisioner:v0.0.27"
  "busybox:1.36"
  "quay.io/prometheus-operator/prometheus-operator:v0.68.0"
  "quay.io/prometheus-operator/prometheus-config-reloader:v0.68.0"
  "quay.io/kiwigrid/k8s-sidecar:1.25.2"
)

docker login $HARBOR -u admin -p $HARBOR_PASSWORD

for img in "${IMAGES[@]}"; do
  name=$(echo $img | sed 's|.*/||')
  docker pull $img
  docker tag  $img $HARBOR/$name
  docker push $HARBOR/$name
  docker rmi  $img $HARBOR/$name
  echo "완료: $HARBOR/$name"
done
