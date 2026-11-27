#!/usr/bin/env bash
# ============================================================
# DevOps bootstrap для Ubuntu (Zenbook и любая свежая машина)
# Ставит: zsh + Oh My Zsh + плагины, Docker, kubectl, kind,
# Terraform (зеркало Яндекса), Helm, VS Code + расширения.
#
# Запуск:  bash devops-bootstrap.sh
# Версии можно переопределить при запуске:
#   TF_VERSION=1.17.2 K8S_MINOR=v1.34 bash devops-bootstrap.sh
# ============================================================
set -euo pipefail

TF_VERSION="${TF_VERSION:-1.17.2}"
K8S_MINOR="${K8S_MINOR:-v1.34}"

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; }

command -v apt-get >/dev/null || { err "Нужен apt (Ubuntu/Debian)"; exit 1; }
SUDO="sudo"; [ "$(id -u)" -eq 0 ] && SUDO=""

# ---------- 0. Базовые пакеты ----------
log "Базовые пакеты"
$SUDO apt-get update
$SUDO apt-get install -y ca-certificates curl wget git unzip gpg fontconfig

# ---------- 1. zsh + Oh My Zsh ----------
log "zsh + Oh My Zsh"
$SUDO apt-get install -y zsh
if [ ! -d "$HOME/.oh-my-zsh" ]; then
  RUNZSH=no CHSH=no KEEP_ZSHRC=yes sh -c \
    "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)"
fi

ZSH_CUSTOM="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
[ -d "$ZSH_CUSTOM/plugins/zsh-autosuggestions" ] || \
  git clone --depth=1 https://github.com/zsh-users/zsh-autosuggestions "$ZSH_CUSTOM/plugins/zsh-autosuggestions"
[ -d "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting" ] || \
  git clone --depth=1 https://github.com/zsh-users/zsh-syntax-highlighting "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting"
[ -d "$ZSH_CUSTOM/themes/powerlevel10k" ] || \
  git clone --depth=1 https://github.com/romkatv/powerlevel10k.git "$ZSH_CUSTOM/themes/powerlevel10k"

touch "$HOME/.zshrc"
if grep -q '^ZSH_THEME=' "$HOME/.zshrc"; then
  sed -i 's|^ZSH_THEME=.*|ZSH_THEME="powerlevel10k/powerlevel10k"|' "$HOME/.zshrc"
else
  echo 'ZSH_THEME="powerlevel10k/powerlevel10k"' >> "$HOME/.zshrc"
fi
if grep -q '^plugins=' "$HOME/.zshrc"; then
  sed -i 's|^plugins=.*|plugins=(git zsh-autosuggestions zsh-syntax-highlighting docker kubectl terraform)|' "$HOME/.zshrc"
else
  echo 'plugins=(git zsh-autosuggestions zsh-syntax-highlighting docker kubectl terraform)' >> "$HOME/.zshrc"
fi

grep -q 'devops extras' "$HOME/.zshrc" || cat >> "$HOME/.zshrc" <<'EOF'

# --- devops extras ---
source <(kubectl completion zsh)
source <(helm completion zsh)
alias k=kubectl
compdef k=kubectl
EOF

# zsh как оболочка по умолчанию
ZSH_PATH="$(command -v zsh)"
if [ "$(getent passwd "$USER" | cut -d: -f7)" != "$ZSH_PATH" ]; then
  $SUDO chsh -s "$ZSH_PATH" "$USER" || warn "chsh не удался — выполните вручную: chsh -s $ZSH_PATH"
fi

# Шрифт MesloLGS NF (для иконок powerlevel10k)
log "Шрифт MesloLGS NF"
mkdir -p "$HOME/.local/share/fonts"
for f in "MesloLGS%20NF%20Regular.ttf" "MesloLGS%20NF%20Bold.ttf" "MesloLGS%20NF%20Italic.ttf" "MesloLGS%20NF%20Bold%20Italic.ttf"; do
  out="${f//%20/ }"
  [ -f "$HOME/.local/share/fonts/$out" ] || \
    curl -fsSL "https://github.com/romkatv/powerlevel10k-media/raw/master/$f" \
      -o "$HOME/.local/share/fonts/$out" || warn "Не скачался шрифт $out"
done
fc-cache -f >/dev/null

# ---------- 2. Docker ----------
if ! command -v docker >/dev/null; then
  log "Docker"
  $SUDO install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | $SUDO gpg --dearmor -o /etc/apt/keyrings/docker.asc
  $SUDO chmod a+r /etc/apt/keyrings/docker.asc
  CODENAME=$(. /etc/os-release && echo "$VERSION_CODENAME")
  if ! curl -fsSL "https://download.docker.com/linux/ubuntu/dists/$CODENAME/Release" >/dev/null; then
    warn "Репозиторий Docker не знает релиз '$CODENAME' — использую noble"
    CODENAME=noble
  fi
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $CODENAME stable" \
    | $SUDO tee /etc/apt/sources.list.d/docker.list >/dev/null
  $SUDO apt-get update
  $SUDO apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  $SUDO usermod -aG docker "$USER"
else
  log "Docker уже установлен — пропускаю"
fi

# ---------- 3. kubectl + kind ----------
if ! command -v kubectl >/dev/null; then
  log "kubectl ($K8S_MINOR)"
  curl -fsSL "https://pkgs.k8s.io/core:/stable:/$K8S_MINOR/deb/Release.key" \
    | $SUDO gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
  echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/$K8S_MINOR/deb/ /" \
    | $SUDO tee /etc/apt/sources.list.d/kubernetes.list >/dev/null
  $SUDO apt-get update && $SUDO apt-get install -y kubectl
else
  log "kubectl уже установлен — пропускаю"
fi

if ! command -v kind >/dev/null; then
  log "kind"
  curl -fsSL -o /tmp/kind https://kind.sigs.k8s.io/dl/latest/kind-linux-amd64
  chmod +x /tmp/kind && $SUDO mv /tmp/kind /usr/local/bin/kind
fi

# ---------- 4. Terraform (зеркало Яндекса — hashicorp.com недоступен из РФ) ----------
if ! command -v terraform >/dev/null; then
  log "Terraform $TF_VERSION (зеркало Яндекса)"
  if curl -fsSL -o /tmp/tf.zip "https://hashicorp-releases.yandexcloud.net/terraform/$TF_VERSION/terraform_${TF_VERSION}_linux_amd64.zip"; then
    unzip -o /tmp/tf.zip -d /tmp >/dev/null
    $SUDO mv /tmp/terraform /usr/local/bin/terraform
    rm -f /tmp/tf.zip
  else
    warn "Terraform $TF_VERSION не скачался. Попробуйте другую версию: TF_VERSION=x.y.z bash devops-bootstrap.sh"
  fi
fi

if [ ! -f "$HOME/.terraformrc" ]; then
  log "Настройка зеркала провайдеров (~/.terraformrc)"
  cat > "$HOME/.terraformrc" <<'EOF'
provider_installation {
  network_mirror {
    url = "https://terraform-mirror.yandexcloud.net/"
    include = ["registry.terraform.io/*/*"]
  }
  direct {
    exclude = ["registry.terraform.io/*/*"]
  }
}
EOF
fi

# ---------- 5. Helm ----------
if ! command -v helm >/dev/null; then
  log "Helm"
  curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash
else
  log "Helm уже установлен — пропускаю"
fi

# ---------- 6. VS Code + расширения ----------
if ! command -v code >/dev/null; then
  log "VS Code"
  wget -qO- https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor \
    | $SUDO tee /usr/share/keyrings/packages.microsoft.gpg >/dev/null
  echo "deb [arch=amd64 signed-by=/usr/share/keyrings/packages.microsoft.gpg] https://packages.microsoft.com/repos/code stable main" \
    | $SUDO tee /etc/apt/sources.list.d/vscode.list >/dev/null
  $SUDO apt-get update && $SUDO apt-get install -y code
fi

log "Расширения VS Code (с ретраями при сетевых таймаутах)"
for ext in ms-azuretools.vscode-docker ms-kubernetes-tools.vscode-kubernetes-tools \
           hashicorp.terraform redhat.vscode-yaml ms-vscode-remote.remote-ssh eamodio.gitlens; do
  ok=""
  for attempt in 1 2 3; do
    if code --install-extension "$ext" >/dev/null 2>&1; then ok=1; break; fi
    warn "Повтор $attempt для $ext"; sleep 3
  done
  [ -n "$ok" ] || err "Не установилось расширение $ext — поставьте вручную из VS Code (Ctrl+Shift+X)"
done

# ---------- Финал ----------
echo
log "Всё готово!"
echo "  1. Перелогиньтесь (Log Out / Log In) — подхватятся группа docker и zsh."
echo "  2. Проверка: docker run hello-world && kubectl version --client && terraform version && helm version --short"
echo "  3. При первом запуске терминала откроется мастер powerlevel10k — ответьте на вопросы про стиль."
echo "  4. В настройках терминала выберите шрифт 'MesloLGS NF', если иконки отображаются квадратиками."
