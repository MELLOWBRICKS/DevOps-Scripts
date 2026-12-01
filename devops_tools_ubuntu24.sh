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

declare -A SELECTED_TOOL
RUN_TOOLS=()
APT_UPDATED=0
BASE_DEPS_READY=0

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
  local exit_code=$?
  trap - EXIT

  local failed=0
  echo
  echo "================== INSTALL SUMMARY =================="
  printf "%-12s | %-10s | %-16s | %s\n" "Tool" "Status" "Method" "Message"
  echo "-----------------------------------------------------"

  for tool in "${TOOLS[@]}"; do
    local st="${STATUS[$tool]:-NotSelected}"
    if [[ -n "${SELECTED_TOOL[$tool]+selected}" ]]; then
      st="${STATUS[$tool]:-NotRun}"
    fi
    local me="${METHOD[$tool]:--}"
    local msg="${MESSAGE[$tool]:-No action recorded.}"
    if [[ -z "${SELECTED_TOOL[$tool]+selected}" ]]; then
      msg="${MESSAGE[$tool]:-Not requested.}"
    fi
    printf "%-12s | %-10s | %-16s | %s\n" "$tool" "$st" "$me" "$msg"
    [[ "$st" == "Failed" ]] && failed=1
  done

  echo "====================================================="
  if [[ "$failed" -eq 1 || "$exit_code" -ne 0 ]]; then
    echo "Completed with failures."
    exit 1
  else
    echo "Completed successfully."
    exit 0
  fi
}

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

check_ubuntu() {
  if [[ ! -f /etc/os-release ]]; then
    echo "/etc/os-release not found."
    return 1
  fi

  # shellcheck disable=SC1091
  source /etc/os-release
  if [[ "${ID:-}" != "ubuntu" ]]; then
    echo "This script supports Ubuntu only. Found: ${PRETTY_NAME:-unknown}"
    return 1
  fi
}

apt_update_once() {
  if [[ "$APT_UPDATED" -eq 0 ]]; then
    retry 3 apt-get update || return 1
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
    tar \
    python3 || return 1

  BASE_DEPS_READY=1
  return 0
}

install_apt_keyring() {
  local url="$1"
  local destination="$2"
  local raw_key
  local keyring

  install -m 0755 -d "$(dirname "$destination")" || return 1
  raw_key="$(mktemp)" || return 1
  keyring="$(mktemp)" || {
    rm -f "$raw_key"
    return 1
  }

  if ! retry 3 curl -fsSL "$url" -o "$raw_key" ||
    ! gpg --dearmor --batch --yes --output "$keyring" "$raw_key" ||
    ! install -m 0644 "$keyring" "$destination"; then
    rm -f "$raw_key" "$keyring"
    return 1
  fi

  rm -f "$raw_key" "$keyring"
}

setup_docker_repo() {
  ensure_base_deps || return 1
  install_apt_keyring https://download.docker.com/linux/ubuntu/gpg /etc/apt/keyrings/docker.gpg || return 1
  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
$(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list || return 1
  apt-get update || return 1
}

setup_hashicorp_repo() {
  ensure_base_deps || return 1
  install_apt_keyring https://apt.releases.hashicorp.com/gpg /usr/share/keyrings/hashicorp-archive-keyring.gpg || return 1
  echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" > /etc/apt/sources.list.d/hashicorp.list || return 1
  apt-get update || return 1
}

setup_kubernetes_repo() {
  ensure_base_deps || return 1
  install_apt_keyring https://pkgs.k8s.io/core:/stable:/v1.31/deb/Release.key /etc/apt/keyrings/kubernetes-apt-keyring.gpg || return 1
  echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.31/deb/ /" > /etc/apt/sources.list.d/kubernetes.list || return 1
  apt-get update || return 1
}

setup_grafana_repo() {
  ensure_base_deps || return 1
  install_apt_keyring https://apt.grafana.com/gpg.key /etc/apt/keyrings/grafana.gpg || return 1
  echo "deb [signed-by=/etc/apt/keyrings/grafana.gpg] https://apt.grafana.com stable main" > /etc/apt/sources.list.d/grafana.list || return 1
  apt-get update || return 1
}

install_git() {
  if retry 3 apt-get install -y git; then
    record_result "git" "OK" "apt" "Installed/updated."
  else
    record_result "git" "Failed" "apt" "Install/update failed."
  fi
}

install_vim() {
  if retry 3 apt-get install -y vim; then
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
  if setup_hashicorp_repo &&
    retry 2 apt-get install -y terraform &&
    command -v terraform >/dev/null 2>&1 &&
    terraform version >/dev/null 2>&1; then
    record_result "terraform" "OK" "apt(hashicorp repo)" "Installed/updated."
    return
  fi

  local version
  version="$(retry 3 curl -fsSL https://checkpoint-api.hashicorp.com/v1/check/terraform |
    sed -nE 's/.*"current_version"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p')"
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

  local workdir
  workdir="$(mktemp -d /tmp/terraform.XXXXXX)" || {
    record_result "terraform" "Failed" "direct" "Could not create temporary directory."
    return
  }
  local zip="${workdir}/terraform.zip"
  if retry 3 curl -fsSL "https://releases.hashicorp.com/terraform/${version}/terraform_${version}_linux_${arch}.zip" -o "$zip" &&
    unzip -o "$zip" -d "$workdir" &&
    install -m 0755 "${workdir}/terraform" /usr/local/bin/terraform &&
    /usr/local/bin/terraform version >/dev/null 2>&1; then
    rm -f "$zip" "${workdir}/terraform" "${workdir}/LICENSE.txt"
    rmdir "$workdir" 2>/dev/null || true
    record_result "terraform" "OK" "direct zip" "Installed/updated from HashiCorp release zip."
  else
    rm -f "$zip" "${workdir}/terraform" "${workdir}/LICENSE.txt"
    rmdir "$workdir" 2>/dev/null || true
    record_result "terraform" "Failed" "apt/direct" "All install methods failed."
  fi
}

install_ansible() {
  if retry 2 apt-get install -y ansible &&
    command -v ansible >/dev/null 2>&1 &&
    ansible --version >/dev/null 2>&1; then
    record_result "ansible" "OK" "apt" "Installed/updated."
    return
  fi

  local venv="/opt/ansible-venv"
  if retry 2 apt-get install -y python3-venv &&
    python3 -m venv "$venv" &&
    retry 3 "$venv/bin/pip" install --upgrade ansible; then
    local executable
    for executable in "$venv"/bin/ansible*; do
      [[ -x "$executable" ]] || continue
      ln -sfn "$executable" "/usr/local/bin/${executable##*/}" || {
        record_result "ansible" "Failed" "venv" "Could not expose Ansible commands in /usr/local/bin."
        return
      }
    done
    if "$venv/bin/ansible" --version >/dev/null 2>&1; then
      record_result "ansible" "OK" "python venv" "Installed in an isolated virtual environment."
      return
    fi
  fi

  if command -v ansible >/dev/null 2>&1 && ansible --version >/dev/null 2>&1; then
    record_result "ansible" "OK" "python venv" "Installed and validated."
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

  ensure_base_deps || {
    record_result "awscli" "Failed" "apt/official zip" "Could not install required download dependencies."
    return
  }

  local arch
  case "$(uname -m)" in
    x86_64) arch="x86_64" ;;
    aarch64|arm64) arch="aarch64" ;;
    *)
      record_result "awscli" "Failed" "apt/direct" "Unsupported architecture $(uname -m)."
      return
      ;;
  esac

  if retry 3 curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${arch}.zip" -o /tmp/awscliv2.zip &&
    unzip -o /tmp/awscliv2.zip -d /tmp &&
    { /tmp/aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin ||
      /tmp/aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin --update; } &&
    /usr/local/bin/aws --version 2>/dev/null | grep -q "aws-cli/2"; then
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
  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *)
      record_result "argocd" "Failed" "direct" "Unsupported architecture $(uname -m)."
      return
      ;;
  esac

  local bin="/tmp/argocd-${arch}"
  if retry 3 curl -fsSL "https://github.com/argoproj/argo-cd/releases/latest/download/argocd-linux-${arch}" -o "$bin" &&
    chmod 0755 "$bin" &&
    "$bin" version --client >/dev/null 2>&1 &&
    install -m 0755 "$bin" /usr/local/bin/argocd &&
    /usr/local/bin/argocd version --client >/dev/null 2>&1; then
    record_result "argocd" "OK" "direct binary" "Installed/updated from official release."
    return
  fi

  record_result "argocd" "Failed" "direct" "All install methods failed."
}

tool_is_healthy() {
  case "$1" in
    git) command -v git >/dev/null 2>&1 && git --version >/dev/null 2>&1 ;;
    vim) command -v vim >/dev/null 2>&1 && vim --version >/dev/null 2>&1 ;;
    docker) command -v docker >/dev/null 2>&1 && docker --version >/dev/null 2>&1 ;;
    terraform) command -v terraform >/dev/null 2>&1 && terraform version >/dev/null 2>&1 ;;
    ansible) command -v ansible >/dev/null 2>&1 && ansible --version >/dev/null 2>&1 ;;
    awscli) command -v aws >/dev/null 2>&1 && aws --version 2>&1 | grep -q "aws-cli/2" ;;
    kubectl) command -v kubectl >/dev/null 2>&1 && kubectl version --client >/dev/null 2>&1 ;;
    prometheus) command -v prometheus >/dev/null 2>&1 && prometheus --version >/dev/null 2>&1 ;;
    grafana) command -v grafana-server >/dev/null 2>&1 && grafana-server -v >/dev/null 2>&1 ;;
    argocd) command -v argocd >/dev/null 2>&1 && argocd version --client >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}

usage() {
  cat <<'USAGE'
Usage: sudo ./devops_tools_ubuntu24.sh [tool options]

With no options, install all tools. Specify one or more options to install
only those tools; already-installed, working tools are skipped.

Options:
  --git --vim --docker --terraform --ansible --awscli
  --kubectl --prometheus --grafana --argocd
  -h, --help
USAGE
}

select_tool() {
  local tool="$1"
  if [[ -z "${SELECTED_TOOL[$tool]+selected}" ]]; then
    SELECTED_TOOL["$tool"]=1
    RUN_TOOLS+=("$tool")
  fi
}

parse_args() {
  if [[ "$#" -eq 0 ]]; then
    RUN_TOOLS=("${TOOLS[@]}")
    for tool in "${TOOLS[@]}"; do
      SELECTED_TOOL["$tool"]=1
    done
    return 0
  fi

  for option in "$@"; do
    case "$option" in
      --git) select_tool git ;;
      --vim) select_tool vim ;;
      --docker) select_tool docker ;;
      --terraform) select_tool terraform ;;
      --ansible) select_tool ansible ;;
      --awscli) select_tool awscli ;;
      --kubectl) select_tool kubectl ;;
      --prometheus) select_tool prometheus ;;
      --grafana) select_tool grafana ;;
      --argocd) select_tool argocd ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        echo "Unknown option: $option" >&2
        usage >&2
        return 1
        ;;
    esac
  done
}

install_selected_tool() {
  case "$1" in
    git) install_git ;;
    vim) install_vim ;;
    docker) install_docker ;;
    terraform) install_terraform ;;
    ansible) install_ansible ;;
    awscli) install_awscli_v2 ;;
    kubectl) install_kubectl ;;
    prometheus) install_prometheus ;;
    grafana) install_grafana ;;
    argocd) install_argocd ;;
  esac
}

main() {
  need_root
  check_ubuntu || return 1

  local pending_tools=()
  local tool
  for tool in "${RUN_TOOLS[@]}"; do
    if tool_is_healthy "$tool"; then
      record_result "$tool" "OK" "existing" "Already installed and working; skipped."
    else
      pending_tools+=("$tool")
    fi
  done

  if [[ "${#pending_tools[@]}" -eq 0 ]]; then
    return 0
  fi

  apt_update_once || {
    for t in "${pending_tools[@]}"; do
      record_result "$t" "Failed" "apt" "Initial apt update failed."
    done
    return 1
  }

  for tool in "${pending_tools[@]}"; do
    install_selected_tool "$tool"
  done
}

if ! parse_args "$@"; then
  exit 2
fi

trap print_summary EXIT
main
