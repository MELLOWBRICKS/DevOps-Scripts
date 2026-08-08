#!/usr/bin/env bash
set -u
set -o pipefail

declare -A STATUS
declare -A METHOD
declare -A MESSAGE

TOOLS=(
  "git"
  "vim"
  "docker"
  "terraform"
  "ansible"
  "awscli"
  "kubectl"
  "prometheus"
  "grafana"
  "argocd"
)

APT_UPDATED=0
BASE_DEPS_READY=0
SUMMARY_PRINTED=0

record_result() {
  local tool="$1"
  local status="$2"
  local method="$3"
  local msg="$4"
  STATUS["$tool"]="$status"
  METHOD["$tool"]="$method"
  MESSAGE["$tool"]="$msg"
}

print_summary() {
  if [[ "$SUMMARY_PRINTED" -eq 1 ]]; then
    return
  fi
  SUMMARY_PRINTED=1

  local failed=0
  echo
  echo "================== INSTALL SUMMARY =================="
  printf "%-12s | %-10s | %-16s | %s\n" "Tool" "Status" "Method" "Message"
  echo "-----------------------------------------------------"

  for tool in "${TOOLS[@]}"; do
    local st="${STATUS[$tool]:-NotRun}"
    local me="${METHOD[$tool]:--}"
    local msg="${MESSAGE[$tool]:-No action recorded.}"
    printf "%-12s | %-10s | %-16s | %s\n" "$tool" "$st" "$me" "$msg"
    [[ "$st" == "Failed" ]] && failed=1
  done

  echo "====================================================="
  if [[ "$failed" -eq 1 ]]; then
    echo "Completed with failures."
    exit 1
  else
    echo "Completed successfully."
    exit 0
  fi
}

trap print_summary EXIT

retry() {
  local attempts="$1"
  shift
  local n=1
  until "$@"; do
    if (( n >= attempts )); then
      return 1
    fi
    sleep 2
    ((n++))
  done
}

need_root() {
  if [[ "$(id -u)" -ne 0 ]]; then
    echo "Run this script with sudo/root."
    exit 1
  fi
}

check_ubuntu_24() {
  if [[ ! -f /etc/os-release ]]; then
    echo "/etc/os-release not found."
    exit 1
  fi

  # shellcheck disable=SC1091
  source /etc/os-release
  if [[ "${ID:-}" != "ubuntu" || "${VERSION_ID:-}" != "24.04" ]]; then
    echo "This script targets Ubuntu 24.04. Found: ${PRETTY_NAME:-unknown}"
  fi
}

apt_update_once() {
  if [[ "$APT_UPDATED" -eq 0 ]]; then
    retry 3 apt-get update
    APT_UPDATED=1
  fi
}

ensure_base_deps() {
  if [[ "$BASE_DEPS_READY" -eq 1 ]]; then
    return 0
  fi

  apt_update_once || return 1
  retry 3 apt-get install -y \
    ca-certificates \
    curl \
    wget \
    gnupg \
    lsb-release \
    software-properties-common \
    apt-transport-https \
    unzip \
    tar || return 1

  BASE_DEPS_READY=1
  return 0
}

setup_docker_repo() {
  ensure_base_deps || return 1
  install -m 0755 -d /etc/apt/keyrings || return 1
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg || return 1
  chmod a+r /etc/apt/keyrings/docker.gpg || return 1
  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
$(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list || return 1
  apt-get update || return 1
}

setup_hashicorp_repo() {
  ensure_base_deps || return 1
  wget -qO- https://apt.releases.hashicorp.com/gpg | gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg || return 1
  echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" > /etc/apt/sources.list.d/hashicorp.list || return 1
  apt-get update || return 1
}

setup_kubernetes_repo() {
  ensure_base_deps || return 1
  install -m 0755 -d /etc/apt/keyrings || return 1
  curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.31/deb/Release.key | gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg || return 1
  chmod 0644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg || return 1
  echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.31/deb/ /" > /etc/apt/sources.list.d/kubernetes.list || return 1
  apt-get update || return 1
}

setup_grafana_repo() {
  ensure_base_deps || return 1
  install -m 0755 -d /etc/apt/keyrings || return 1
  wget -q -O - https://apt.grafana.com/gpg.key | gpg --dearmor -o /etc/apt/keyrings/grafana.gpg || return 1
  chmod 0644 /etc/apt/keyrings/grafana.gpg || return 1
  echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" > /etc/apt/sources.list.d/grafana.list || return 1
  apt-get update || return 1
}

install_git() {
  if retry 3 apt-get install -y --only-upgrade git || retry 3 apt-get install -y git; then
    record_result "git" "OK" "apt" "Installed/updated."
  else
    record_result "git" "Failed" "apt" "Install/update failed."
  fi
}

install_vim() {
  if retry 3 apt-get install -y --only-upgrade vim || retry 3 apt-get install -y vim; then
    record_result "vim" "OK" "apt" "Installed/updated."
  else
    record_result "vim" "Failed" "apt" "Install/update failed."
  fi
}

install_docker() {
  if setup_docker_repo &&
    retry 2 apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin; then
    record_result "docker" "OK" "apt(docker repo)" "Installed/updated Docker Engine + CLI."
    return
  fi

  if retry 2 apt-get install -y docker.io; then
    record_result "docker" "OK" "apt(ubuntu)" "Installed/updated via docker.io fallback."
    return
  fi

  if curl -fsSL https://get.docker.com -o /tmp/get-docker.sh &&
    sh /tmp/get-docker.sh; then
    record_result "docker" "OK" "curl script" "Installed/updated via get.docker.com fallback."
    return
  fi

  record_result "docker" "Failed" "apt/curl" "All install methods failed."
}

install_terraform() {
  if setup_hashicorp_repo && retry 2 apt-get install -y terraform; then
    record_result "terraform" "OK" "apt(hashicorp repo)" "Installed/updated."
    return
  fi

  local version
  version="$(curl -fsSL https://checkpoint-api.hashicorp.com/v1/check/terraform | grep -oE '"current_version":"[^"]+"' | cut -d'"' -f4)"
  if [[ -z "${version:-}" ]]; then
    record_result "terraform" "Failed" "apt/direct" "Could not determine latest version."
    return
  fi

  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *)
      record_result "terraform" "Failed" "direct" "Unsupported architecture $(uname -m)."
      return
      ;;
  esac

  local zip="/tmp/terraform_${version}_linux_${arch}.zip"
  if curl -fsSL "https://releases.hashicorp.com/terraform/${version}/terraform_${version}_linux_${arch}.zip" -o "$zip" &&
    unzip -o "$zip" -d /tmp &&
    install -m 0755 /tmp/terraform /usr/local/bin/terraform; then
    record_result "terraform" "OK" "direct zip" "Installed/updated from HashiCorp release zip."
  else
    record_result "terraform" "Failed" "apt/direct" "All install methods failed."
  fi
}

install_ansible() {
  if retry 2 apt-get install -y ansible; then
    record_result "ansible" "OK" "apt" "Installed/updated."
    return
  fi

  if retry 2 apt-get install -y python3-pip &&
    python3 -m pip install --upgrade ansible; then
    record_result "ansible" "OK" "pip" "Installed/updated via pip fallback."
    return
  fi

  record_result "ansible" "Failed" "apt/pip" "All install methods failed."
}

install_awscli_v2() {
  if retry 2 apt-get install -y awscli; then
    if aws --version 2>/dev/null | grep -q "aws-cli/2"; then
      record_result "awscli" "OK" "apt" "Installed/updated AWS CLI v2."
      return
    fi
  fi

  local arch
  case "$(uname -m)" in
    x86_64) arch="x86_64" ;;
    aarch64|arm64) arch="aarch64" ;;
    *)
      record_result "awscli" "Failed" "apt/direct" "Unsupported architecture $(uname -m)."
      return
      ;;
  esac

  if curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${arch}.zip" -o /tmp/awscliv2.zip &&
    unzip -o /tmp/awscliv2.zip -d /tmp &&
    /tmp/aws/install --update &&
    aws --version 2>/dev/null | grep -q "aws-cli/2"; then
    record_result "awscli" "OK" "official zip" "Installed/updated AWS CLI v2."
    return
  fi

  record_result "awscli" "Failed" "apt/direct" "All install methods failed."
}

install_kubectl() {
  if setup_kubernetes_repo &&
    retry 2 apt-get install -y kubectl; then
    record_result "kubectl" "OK" "apt(k8s repo)" "Installed/updated."
    return
  fi

  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *)
      record_result "kubectl" "Failed" "apt/direct" "Unsupported architecture $(uname -m)."
      return
      ;;
  esac

  local version
  version="$(curl -fsSL https://dl.k8s.io/release/stable.txt)"
  if [[ -z "${version:-}" ]]; then
    record_result "kubectl" "Failed" "apt/direct" "Could not resolve latest kubectl version."
    return
  fi

  local bin="/tmp/kubectl"
  local sha="/tmp/kubectl.sha256"
  if curl -fsSL "https://dl.k8s.io/release/${version}/bin/linux/${arch}/kubectl" -o "$bin" &&
    curl -fsSL "https://dl.k8s.io/release/${version}/bin/linux/${arch}/kubectl.sha256" -o "$sha" &&
    echo "$(cat "$sha")  $bin" | sha256sum --check &&
    install -m 0755 "$bin" /usr/local/bin/kubectl; then
    record_result "kubectl" "OK" "direct binary" "Installed/updated from official binary."
    return
  fi

  record_result "kubectl" "Failed" "apt/direct" "All install methods failed."
}

install_prometheus() {
  if retry 2 apt-get install -y prometheus; then
    record_result "prometheus" "OK" "apt" "Installed/updated."
    return
  fi

  local tag
  tag="$(curl -fsSL https://api.github.com/repos/prometheus/prometheus/releases/latest | grep -oE '"tag_name":\s*"[^"]+"' | head -n1 | cut -d'"' -f4)"
  if [[ -z "${tag:-}" ]]; then
    record_result "prometheus" "Failed" "apt/tarball" "Could not determine latest Prometheus version."
    return
  fi

  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *)
      record_result "prometheus" "Failed" "apt/tarball" "Unsupported architecture $(uname -m)."
      return
      ;;
  esac

  local version="${tag#v}"
  local file="prometheus-${version}.linux-${arch}.tar.gz"
  local dir="/tmp/prometheus-${version}.linux-${arch}"

  if curl -fsSL "https://github.com/prometheus/prometheus/releases/download/${tag}/${file}" -o "/tmp/${file}" &&
    tar -xzf "/tmp/${file}" -C /tmp &&
    install -m 0755 "${dir}/prometheus" /usr/local/bin/prometheus &&
    install -m 0755 "${dir}/promtool" /usr/local/bin/promtool; then
    record_result "prometheus" "OK" "official tarball" "Installed/updated binaries."
    return
  fi

  record_result "prometheus" "Failed" "apt/tarball" "All install methods failed."
}

install_grafana() {
  if setup_grafana_repo &&
    retry 2 apt-get install -y grafana; then
    record_result "grafana" "OK" "apt(grafana repo)" "Installed/updated."
    return
  fi

  local tag
  tag="$(curl -fsSL https://api.github.com/repos/grafana/grafana/releases/latest | grep -oE '"tag_name":\s*"[^"]+"' | head -n1 | cut -d'"' -f4)"
  if [[ -z "${tag:-}" ]]; then
    record_result "grafana" "Failed" "apt/deb" "Could not determine latest Grafana version."
    return
  fi

  local version="${tag#v}"
  local deb="/tmp/grafana_${version}_amd64.deb"
  if [[ "$(uname -m)" != "x86_64" ]]; then
    record_result "grafana" "Failed" "apt/deb" "Fallback .deb supports amd64 only."
    return
  fi

  if curl -fsSL "https://dl.grafana.com/oss/release/grafana_${version}_amd64.deb" -o "$deb" &&
    (dpkg -i "$deb" || apt-get -f install -y) &&
    command -v grafana-server >/dev/null 2>&1; then
    record_result "grafana" "OK" "official deb" "Installed/updated from official .deb."
    return
  fi

  record_result "grafana" "Failed" "apt/deb" "All install methods failed."
}

install_argocd() {
  local tag
  tag="$(curl -fsSL https://api.github.com/repos/argoproj/argo-cd/releases/latest | grep -oE '"tag_name":\s*"[^"]+"' | head -n1 | cut -d'"' -f4)"
  if [[ -z "${tag:-}" ]]; then
    record_result "argocd" "Failed" "direct" "Could not determine latest ArgoCD version."
    return
  fi

  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *)
      record_result "argocd" "Failed" "direct" "Unsupported architecture $(uname -m)."
      return
      ;;
  esac

  local bin="/tmp/argocd"
  if curl -fsSL "https://github.com/argoproj/argo-cd/releases/download/${tag}/argocd-linux-${arch}" -o "$bin" &&
    install -m 0755 "$bin" /usr/local/bin/argocd; then
    record_result "argocd" "OK" "direct binary" "Installed/updated from official release."
    return
  fi

  record_result "argocd" "Failed" "direct" "All install methods failed."
}

main() {
  need_root
  check_ubuntu_24
  apt_update_once || {
    for t in "${TOOLS[@]}"; do
      record_result "$t" "Failed" "apt" "Initial apt update failed."
    done
    return
  }

  install_git
  install_vim
  install_docker
  install_terraform
  install_ansible
  install_awscli_v2
  install_kubectl
  install_prometheus
  install_grafana
  install_argocd
}

main
