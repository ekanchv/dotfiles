# Shared helpers. Sourced by install.sh.

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*" >&2; }
die() {
    printf '\033[1;31merror:\033[0m %s\n' "$*" >&2
    exit 1
}

require_ubuntu() {
    [[ -r /etc/os-release ]] && . /etc/os-release
    [[ "${ID:-}" == ubuntu ]] || die "this script targets Ubuntu (found ${ID:-unknown})"
}

# Run as root without sudo (containers), otherwise cache sudo credentials up front.
init_sudo() {
    if [[ $EUID -eq 0 ]]; then
        SUDO=""
    else
        SUDO="sudo"
        # Passwordless sudo first: `sudo -v` still prompts when any sudoers entry for
        # the user needs a password (verifypw=all), e.g. a devbox's stock %sudo line.
        sudo -n true 2>/dev/null || sudo -v
        # Keep the sudo timestamp fresh during long builds (python, tmux).
        while true; do
            sudo -n true
            sleep 50
            kill -0 "$$" 2>/dev/null || exit
        done 2>/dev/null &
    fi
    export DEBIAN_FRONTEND=noninteractive
}

# Architecture names as used by the various release tarballs.
case "$(uname -m)" in
    x86_64) ARCH_DEB=amd64 ARCH_X=x64 ARCH_RAW=x86_64 ;;
    aarch64 | arm64) ARCH_DEB=arm64 ARCH_X=arm64 ARCH_RAW=arm64 ;;
    *) die "unsupported architecture: $(uname -m)" ;;
esac

apt_install() { $SUDO apt-get install -y --no-install-recommends "$@"; }

# True when `cmd` exists and its version output contains `want`.
has_version() {
    local cmd="$1" want="$2" flag="${3:---version}"
    command -v "$cmd" >/dev/null 2>&1 && "$cmd" "$flag" 2>&1 | grep -qF "$want"
}

# True when version $1 >= version $2 (dotted numbers, compared with sort -V).
version_ge() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" == "$2" ]]; }

# True when a docker CLI is on PATH that apt didn't install (e.g. a devbox's own).
docker_provided() {
    local docker
    docker="$(command -v docker 2>/dev/null)" || return 1
    ! dpkg -S "$(readlink -f "$docker")" >/dev/null 2>&1
}

# Add a Launchpad PPA ("owner/name") the way add-apt-repository does, without it:
# its #!/usr/bin/python3 breaks when an image repoints python3 (a devbox uses 3.10,
# while apt's python bindings are built for the distro python).
add_ppa() {
    local owner="${1%/*}" name="${1#*/}" fpr keyring
    keyring="/usr/share/keyrings/ppa-$owner-$name.gpg"
    fpr="$(curl -fsSL "https://api.launchpad.net/1.0/~$owner/+archive/ubuntu/$name" |
        grep -o '"signing_key_fingerprint": *"[0-9A-F]*"' | grep -o '[0-9A-F]\{40\}')" ||
        die "could not look up the signing key of ppa:$1"
    curl -fsSL "https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x$fpr" |
        gpg --dearmor | $SUDO tee "$keyring" >/dev/null
    echo "deb [signed-by=$keyring] https://ppa.launchpadcontent.net/$owner/$name/ubuntu $UBUNTU_CODENAME main" |
        $SUDO tee "/etc/apt/sources.list.d/ppa-$owner-$name.list" >/dev/null
}

# Download a URL into a fresh temp dir and echo the file path.
fetch() {
    local url="$1" dir
    dir="$(mktemp -d)"
    curl -fsSL --retry 3 -o "$dir/${url##*/}" "$url"
    echo "$dir/${url##*/}"
}

# Newest release tag of a GitHub repo (without a leading "v"), read from the
# /releases/latest redirect so it doesn't count against the API rate limit.
github_latest() {
    local url
    url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest")"
    url="${url##*/}"
    echo "${url#v}"
}

# Newest stable Node release (the index also lists alpha/rc builds).
node_latest() {
    curl -fsSL https://nodejs.org/dist/index.json |
        jq -r '[.[].version | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))][0] | ltrimstr("v")'
}
go_latest() { curl -fsSL 'https://go.dev/VERSION?m=text' | sed -n '1s/^go//p'; }

# If $var is "latest", replace it with the output of the given command.
pin_latest() {
    local var="$1" value
    shift
    [[ "${!var}" == latest ]] || return 0
    value="$("$@")" && [[ -n "$value" ]] || die "could not resolve latest $var"
    printf -v "$var" '%s' "$value"
    info "$var -> $value"
}

# Resolve any "latest" in versions.env (PYTHON_VERSION is resolved by pyenv itself).
resolve_versions() {
    log "versions"
    pin_latest CHEZMOI_VERSION github_latest twpayne/chezmoi
    pin_latest PYENV_VERSION github_latest pyenv/pyenv
    pin_latest NEOVIM_VERSION github_latest neovim/neovim
    pin_latest NODE_VERSION node_latest
    pin_latest GO_VERSION go_latest
    pin_latest TREE_SITTER_VERSION github_latest tree-sitter/tree-sitter
    pin_latest QUARTO_VERSION github_latest quarto-dev/quarto-cli
    pin_latest BAZELISK_VERSION github_latest bazelbuild/bazelisk
    pin_latest GHOSTTY_DEB_TAG github_latest mkasberg/ghostty-ubuntu
}
