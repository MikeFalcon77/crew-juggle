#!/bin/sh
# install.sh: checks what crew-juggle needs on macOS and Linux and, with
# --install, installs what is missing. Windows: install.ps1.
#
#   ./install.sh                 can this machine run the demo? (an engine and compose)
#   ./install.sh --dev           ... and build, test and develop it (Rust, Node, protoc, ...)
#   ./install.sh --dev --install install what is missing, after asking
#
# The demo runs on any of: Kiri, Docker (Docker Desktop, Docker Engine, or any
# docker context), Podman. Plain POSIX sh: bash, dash and busybox ash run it.

# The probe_* functions are called by name (probe_$engine).
# shellcheck disable=SC2329

set -u

usage() {
	cat <<'EOF'
Usage: ./install.sh [--dev] [--install] [--yes] [--engine auto|docker|kiri|podman]

Checks the prerequisites of crew-juggle and prints how to fix what is missing.

  --dev        also check the development tools (Rust, Node, protoc, Python, make, ...)
  --install    install what is missing with the system package manager (asks first)
  -y, --yes    do not ask before installing
  --engine E   container engine to check: auto (default), docker, kiri or podman
  -h, --help   this text

Exit code: 0 when everything required is there (warnings allowed), 1 when
something is missing, 2 for a usage error. NO_COLOR=1 turns colours off.
EOF
}

DEV=0
INSTALL=0
YES=0
ENGINE=auto
ARGS_NO_INSTALL=""
while [ $# -gt 0 ]; do
	case "$1" in
	--dev) DEV=1; ARGS_NO_INSTALL="$ARGS_NO_INSTALL --dev" ;;
	--install) INSTALL=1 ;;
	-y | --yes) YES=1 ;;
	--engine)
		[ $# -ge 2 ] || { echo "--engine needs a value" >&2; exit 2; }
		ENGINE=$2; shift ;;
	--engine=*) ENGINE=${1#--engine=} ;;
	-h | --help) usage; exit 0 ;;
	*) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
	esac
	shift
done
case "$ENGINE" in
auto | docker | kiri | podman) ;;
*) echo "--engine must be auto, docker, kiri or podman, not '$ENGINE'" >&2; exit 2 ;;
esac
[ "$ENGINE" = auto ] || ARGS_NO_INSTALL="$ARGS_NO_INSTALL --engine $ENGINE"

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
cd "$SCRIPT_DIR" || exit 1

# -------- Output --------

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
	C_OK=$(printf '\033[32m'); C_WARN=$(printf '\033[33m'); C_MISS=$(printf '\033[31m')
	C_DIM=$(printf '\033[2m'); C_BOLD=$(printf '\033[1m'); C_OFF=$(printf '\033[0m')
else
	C_OK=; C_WARN=; C_MISS=; C_DIM=; C_BOLD=; C_OFF=
fi

N_MISS=0
N_WARN=0
TO_INSTALL=""      # keys of what --install would install, e.g. " node protoc"
MANUAL_STEPS=""    # fixes --install cannot do, one per line

heading() { printf '\n%s%s%s\n' "$C_BOLD" "$1" "$C_OFF"; }
line() { printf '  %s%-5s%s %-16s %s\n' "$1" "$2" "$C_OFF" "$3" "$4"; }
fixline() { [ -n "$1" ] && printf '  %s      %-16s fix: %s%s\n' "$C_DIM" "" "$1" "$C_OFF"; return 0; }
note() { printf '  %s      %-16s %s%s\n' "$C_DIM" "" "$1" "$C_OFF"; }
ok() { line "$C_OK" ok "$1" "$2"; }

# want KEY: --install can install KEY; FIX: what to run by hand
want() {
	case " $TO_INSTALL " in *" $1 "*) ;; *) TO_INSTALL="$TO_INSTALL $1" ;; esac
}
manual() { MANUAL_STEPS="$MANUAL_STEPS$1
"; }

# miss NAME DETAIL [KEY]: required and missing. KEY is what --install installs.
miss() {
	N_MISS=$((N_MISS + 1))
	line "$C_MISS" miss "$1" "$2"
	if [ -n "${3:-}" ]; then want "$3"; fixline "$(fix_for "$3")"; fi
}
# warn NAME DETAIL [KEY]
warn() {
	N_WARN=$((N_WARN + 1))
	line "$C_WARN" warn "$1" "$2"
	if [ -n "${3:-}" ]; then want "$3"; fixline "$(fix_for "$3")"; fi
}
# miss_manual NAME DETAIL FIX: missing, and --install does not fix it.
miss_manual() {
	N_MISS=$((N_MISS + 1)); line "$C_MISS" miss "$1" "$2"; fixline "$3"; manual "$3"
}
warn_manual() {
	N_WARN=$((N_WARN + 1)); line "$C_WARN" warn "$1" "$2"; fixline "$3"
}

has() { command -v "$1" >/dev/null 2>&1; }
first_line() { sed -n '1p'; }
version_of() { grep -Eo '[0-9]+(\.[0-9]+)+' | head -n 1; }

# ver_ge A B: A >= B, comparing dot-separated numbers.
ver_ge() {
	awk -v a="$1" -v b="$2" 'BEGIN {
		n = split(a, x, "."); m = split(b, y, "."); k = n > m ? n : m
		for (i = 1; i <= k; i++) { if (x[i] + 0 > y[i] + 0) exit 0; if (x[i] + 0 < y[i] + 0) exit 1 }
		exit 0 }'
}

# with_timeout SECONDS CMD...: a hung engine socket must not hang the script.
# Output goes through temp files: a child the command forks (a compose
# provider, a wrapper script) could otherwise hold $(...) open after the kill.
with_timeout() {
	secs=$1; shift
	wt_out=$(mktemp 2>/dev/null || mktemp -t cj); wt_err=$(mktemp 2>/dev/null || mktemp -t cj)
	"$@" >"$wt_out" 2>"$wt_err" </dev/null &
	cmd_pid=$!
	(sleep "$secs"; kill "$cmd_pid" 2>/dev/null) >/dev/null 2>&1 &
	watch_pid=$!
	wait "$cmd_pid"; rc=$?
	kill "$watch_pid" 2>/dev/null; wait "$watch_pid" 2>/dev/null
	cat "$wt_out"; cat "$wt_err" >&2
	rm -f "$wt_out" "$wt_err"
	return $rc
}

# rustup reads rust-toolchain.toml in this folder and would install the pinned
# toolchain on any call: query it from / and with auto-install off.
rustup_q() { (cd / && RUSTUP_AUTO_INSTALL=0 rustup "$@"); }

# -------- Platform --------

OS=$(uname -s)
case "$OS" in
Darwin) PLATFORM=macos; PLATFORM_NAME="macOS $(sw_vers -productVersion 2>/dev/null)" ;;
Linux)
	PLATFORM=linux
	PLATFORM_NAME=Linux
	if [ -r /etc/os-release ]; then
		# shellcheck disable=SC1091
		PLATFORM_NAME=$(. /etc/os-release && echo "${PRETTY_NAME:-Linux}")
	fi
	grep -qi microsoft /proc/version 2>/dev/null && PLATFORM_NAME="$PLATFORM_NAME (WSL)"
	;;
MINGW* | MSYS* | CYGWIN*)
	echo "This is Windows: run install.ps1 instead:"
	echo "  powershell -ExecutionPolicy Bypass -File .\\install.ps1"
	exit 2 ;;
*) echo "Unsupported system: $OS (macOS and Linux are supported; Windows: install.ps1)" >&2; exit 2 ;;
esac

PM=
if [ "$PLATFORM" = macos ]; then
	has brew && PM=brew
else
	for p in apt-get dnf pacman zypper apk; do
		if has "$p"; then PM=$p; break; fi
	done
fi

SUDO=
if [ "$PLATFORM" = linux ] && [ "$(id -u)" != 0 ]; then
	SUDO="sudo "
fi

# The macOS Command Line Tools. Without them /usr/bin/git, make, cc and python3
# are stubs that open an install dialog, so they are not run then.
CLT=1
if [ "$PLATFORM" = macos ] && ! xcode-select -p >/dev/null 2>&1; then CLT=0; fi
real_tool() {
	p=$(command -v "$1" 2>/dev/null) || return 1
	if [ "$CLT" = 0 ]; then
		case "$p" in /usr/bin/*) return 1 ;; esac
	fi
	return 0
}

RUST_CHANNEL=$(sed -n 's/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"\(.*\)".*/\1/p' rust-toolchain.toml 2>/dev/null | head -n 1)
[ -n "$RUST_CHANNEL" ] || RUST_CHANNEL=stable
NODE_MIN=24
PYTHON_MIN=3.9
MEM_MIN_GIB=4
DISK_MIN_GIB=10
DEMO_PORT=8080

# -------- How to install each part (the fix lines and --install) --------

RUSTUP_SH="curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain $RUST_CHANNEL"

# Packages of KEY for the package manager in use. Alternatives: a|b (first one available).
pkgs_for() {
	case "$PM:$1" in
	brew:git) echo git ;;
	brew:node) echo node ;;
	brew:protoc) echo protobuf ;;
	brew:cmake) echo cmake ;;
	brew:python) echo python ;;
	brew:podman) echo "podman podman-compose" ;;
	brew:docker) echo "--cask docker" ;;

	apt-get:git) echo git ;;
	apt-get:make) echo make ;;
	apt-get:cc) echo "build-essential pkg-config" ;;
	apt-get:cmake) echo cmake ;;
	apt-get:protoc) echo "protobuf-compiler libprotobuf-dev" ;;
	apt-get:python) echo "python3 python3-venv python3-pip" ;;
	apt-get:venv) echo "python3-venv" ;;
	apt-get:node) echo "nodejs npm" ;;
	apt-get:curl) echo "curl ca-certificates" ;;
	apt-get:docker) echo "docker.io docker-compose-v2|docker-compose-plugin|docker-compose docker-buildx|docker-buildx-plugin" ;;
	apt-get:compose) echo "docker-compose-v2|docker-compose-plugin|docker-compose" ;;
	apt-get:buildx) echo "docker-buildx|docker-buildx-plugin" ;;
	apt-get:podman) echo "podman podman-compose|docker-compose-v2" ;;

	dnf:git) echo git ;;
	dnf:make) echo make ;;
	dnf:cc) echo "gcc gcc-c++ pkgconf-pkg-config" ;;
	dnf:cmake) echo cmake ;;
	dnf:protoc) echo "protobuf-compiler protobuf-devel" ;;
	dnf:python | dnf:venv) echo "python3 python3-pip" ;;
	dnf:node) echo "nodejs npm" ;;
	dnf:curl) echo "curl ca-certificates" ;;
	dnf:docker) echo "moby-engine|docker-ce docker-compose|docker-compose-plugin docker-buildx|docker-buildx-plugin" ;;
	dnf:compose) echo "docker-compose|docker-compose-plugin" ;;
	dnf:buildx) echo "docker-buildx|docker-buildx-plugin" ;;
	dnf:podman) echo "podman podman-compose" ;;

	pacman:git) echo git ;;
	pacman:make) echo make ;;
	pacman:cc) echo base-devel ;;
	pacman:cmake) echo cmake ;;
	pacman:protoc) echo protobuf ;;
	pacman:python | pacman:venv) echo "python python-pip" ;;
	pacman:node) echo "nodejs npm" ;;
	pacman:curl) echo curl ;;
	pacman:docker) echo "docker docker-compose docker-buildx" ;;
	pacman:compose) echo docker-compose ;;
	pacman:buildx) echo docker-buildx ;;
	pacman:podman) echo "podman podman-compose" ;;

	zypper:git) echo git ;;
	zypper:make) echo make ;;
	zypper:cc) echo "gcc gcc-c++ pkg-config" ;;
	zypper:cmake) echo cmake ;;
	zypper:protoc) echo protobuf-devel ;;
	zypper:python | zypper:venv) echo "python3 python3-pip" ;;
	zypper:node) echo "nodejs24|nodejs npm24|npm" ;;
	zypper:curl) echo curl ;;
	zypper:docker) echo "docker docker-compose docker-buildx" ;;
	zypper:compose) echo docker-compose ;;
	zypper:buildx) echo docker-buildx ;;
	zypper:podman) echo "podman podman-compose|docker-compose" ;;

	apk:git) echo git ;;
	apk:make) echo make ;;
	apk:cc) echo "build-base pkgconf" ;;
	apk:cmake) echo cmake ;;
	apk:protoc) echo "protoc|protobuf protobuf-dev" ;;
	apk:python | apk:venv) echo "python3 py3-pip" ;;
	apk:node) echo "nodejs npm" ;;
	apk:curl) echo "curl ca-certificates" ;;
	apk:docker) echo "docker docker-cli-compose docker-cli-buildx" ;;
	apk:compose) echo docker-cli-compose ;;
	apk:buildx) echo docker-cli-buildx ;;
	apk:podman) echo "podman podman-compose|docker-cli-compose" ;;
	esac
}

pm_install_cmd() {
	case "$PM" in
	brew) echo "brew install" ;;
	apt-get) echo "${SUDO}apt-get install -y" ;;
	dnf) echo "${SUDO}dnf install -y" ;;
	pacman) echo "${SUDO}pacman -Syu --needed --noconfirm" ;;
	zypper) echo "${SUDO}zypper --non-interactive install" ;;
	apk) echo "${SUDO}apk add" ;;
	esac
}

# Shown packages: the first alternative of each.
pkgs_shown() { pkgs_for "$1" | tr ' ' '\n' | sed 's/|.*//' | tr '\n' ' ' | sed 's/ *$//'; }

# The fix line for KEY.
fix_for() {
	key=$1
	case "$key" in
	rust)
		if [ "$PLATFORM" = linux ] && ! has curl; then echo "install curl, then: $RUSTUP_SH"; else echo "$RUSTUP_SH"; fi
		return ;;
	toolchain) echo "rustup toolchain install   (in this folder; reads rust-toolchain.toml)"; return ;;
	clt) echo "xcode-select --install"; return ;;
	docker-start)
		if [ "$PLATFORM" = macos ]; then echo "start Docker Desktop: open -a Docker"
		elif [ -n "$(docker_start_cmd)" ]; then docker_start_cmd
		else echo "start the Docker daemon: ${SUDO}dockerd"; fi
		return ;;
	docker-group) echo "${SUDO}usermod -aG docker \$USER, then log out and in again"; return ;;
	podman-machine) echo "podman machine init && podman machine start"; return ;;
	node)
		case "$(node_plan)" in
		nodesource) node_source_cmd; return ;;
		manual) node_manual_hint; return ;;
		esac ;;
	esac
	if [ -z "$PM" ]; then
		if [ "$PLATFORM" = macos ]; then
			echo "install Homebrew (https://brew.sh), then run ./install.sh --install"
		else
			echo "install $key with your package manager"
		fi
		return
	fi
	p=$(pkgs_shown "$key")
	[ -n "$p" ] || { echo "install $key with your package manager"; return; }
	echo "$(pm_install_cmd) $p"
}

# Where Node NODE_MIN+ comes from: pm (the package manager has it), nodesource
# (apt or dnf would install an older Node, as Ubuntu 24.04 and Debian 12 do,
# or cannot say), manual (no package of it here, e.g. Alpine 3.22).
node_plan() {
	m=$(pm_node_major)
	case "$PM" in
	apt-get | dnf)
		case "$m" in '' | *[!0-9]*) echo nodesource; return ;; esac
		if [ "$m" -lt "$NODE_MIN" ]; then echo nodesource; else echo pm; fi ;;
	apk | pacman)
		case "$m" in '' | *[!0-9]*) echo pm; return ;; esac
		if [ "$m" -lt "$NODE_MIN" ]; then echo manual; else echo pm; fi ;;
	*) echo pm ;;
	esac
}

node_manual_hint() {
	if [ "$PM" = apk ]; then
		echo "this Alpine release has no Node $NODE_MIN package: use Alpine 3.23+ (apk add nodejs npm) or a musl build from https://unofficial-builds.nodejs.org"
	else
		echo "install Node $NODE_MIN+ with fnm (https://github.com/Schniz/fnm): fnm install $NODE_MIN"
	fi
}

# The command that starts the Docker daemon on this Linux, or nothing.
docker_start_cmd() {
	if has systemctl && [ -d /run/systemd/system ]; then echo "${SUDO}systemctl enable --now docker"
	elif has rc-service; then echo "${SUDO}rc-update add docker default && ${SUDO}rc-service docker start"
	elif has service; then echo "${SUDO}service docker start"
	fi
}

node_source_cmd() {
	case "$PM" in
	apt-get) echo "curl -fsSL https://deb.nodesource.com/setup_${NODE_MIN}.x | ${SUDO}bash - && ${SUDO}apt-get install -y nodejs" ;;
	dnf) echo "curl -fsSL https://rpm.nodesource.com/setup_${NODE_MIN}.x | ${SUDO}bash - && ${SUDO}dnf install -y nodejs" ;;
	brew) echo "brew install node" ;;
	*) echo "install Node $NODE_MIN+ with fnm (https://github.com/Schniz/fnm): fnm install $NODE_MIN" ;;
	esac
}

# -------- Container engine --------

# Each probe sets E_* and returns 0 (works), 1 (not installed) or 2 (installed,
# not working; E_PROBLEM, E_KEY or E_FIX say why and how to fix it).
reset_probe() {
	E_NAME=; E_DETAIL=; E_COMPOSE=; E_COMPOSE_VER=; E_MEM=; E_PROBLEM=; E_KEY=; E_FIX=
	E_PART=engine; E_BUILDX=1
}

KIRI_BIN=
find_kiri() {
	if has kiri; then KIRI_BIN=$(command -v kiri)
	elif [ -x "$HOME/.kiri/bin/kiri" ]; then KIRI_BIN="$HOME/.kiri/bin/kiri"
	elif [ -x /Applications/Kiri.app/Contents/MacOS/kiri ]; then KIRI_BIN=/Applications/Kiri.app/Contents/MacOS/kiri
	else return 1; fi
}

probe_kiri() {
	reset_probe
	E_NAME=Kiri
	find_kiri || return 1
	ver=$("$KIRI_BIN" --version 2>/dev/null | version_of)
	status=$(with_timeout 15 "$KIRI_BIN" engine status 2>&1)
	if ! printf '%s\n' "$status" | grep -qi 'engine:[[:space:]]*running'; then
		E_PROBLEM="Kiri $ver is installed, its engine is not running"
		E_FIX="kiri start   (or open the Kiri app)"
		return 2
	fi
	E_DETAIL="Kiri $ver, engine running"
	E_MEM=$(with_timeout 15 "$KIRI_BIN" info --format '{{.MemTotal}}' 2>/dev/null)
	cv=$(with_timeout 15 "$KIRI_BIN" compose version --short 2>/dev/null | version_of)
	if [ -z "$cv" ]; then
		E_PART=compose; E_PROBLEM="kiri compose does not work"
		E_FIX="kiri doctor   (it says what to run)"
		return 2
	fi
	if has kiri; then E_COMPOSE="kiri compose"; else E_COMPOSE="$KIRI_BIN compose"; fi
	E_COMPOSE_VER=$cv
	return 0
}

probe_docker() {
	reset_probe
	E_NAME=Docker
	has docker || return 1
	ctx=$(docker context show 2>/dev/null)
	out=$(with_timeout 20 docker info --format '{{.OperatingSystem}}|{{.MemTotal}}|{{.ServerVersion}}' 2>&1)
	rc=$?
	if [ "$rc" != 0 ] || [ -z "$out" ] || printf '%s' "$out" | grep -q 'Cannot connect\|permission denied\|error during connect'; then
		reason=$(printf '%s\n' "$out" | grep -v '^[[:space:]]*$' | tail -n 1)
		if printf '%s' "$out" | grep -qi 'permission denied'; then
			E_PROBLEM="docker cannot reach the daemon: permission denied"; E_KEY=docker-group
			# Already in the group (id -nG USER reads the group database), only
			# this login does not have it yet.
			if id -nG "$(id -un)" 2>/dev/null | tr ' ' '\n' | grep -qx docker; then
				E_PROBLEM="$E_PROBLEM; you are in the docker group, this login is not yet"
				E_FIX="log out and in again (or run: newgrp docker)"
			fi
		elif [ "$PLATFORM" = linux ] && [ -z "${DOCKER_HOST:-}" ] && [ "${ctx:-default}" = default ]; then
			E_PROBLEM="the Docker daemon is not running"; E_KEY=docker-start
			[ -n "$(docker_start_cmd)" ] || E_FIX="start the Docker daemon: ${SUDO}dockerd   (no systemd or OpenRC here)"
		elif [ "$PLATFORM" = macos ] && [ -d /Applications/Docker.app ]; then
			E_PROBLEM="Docker Desktop is not running (context ${ctx:-default})"; E_KEY=docker-start
		else
			E_PROBLEM="docker (context ${ctx:-default}) reaches no engine: ${reason:-no answer}"
			E_FIX="start your engine (Docker Desktop, Kiri, ...) or pick one: docker context use NAME"
		fi
		return 2
	fi
	os=${out%%|*}; rest=${out#*|}; E_MEM=${rest%%|*}; sv=${rest#*|}
	case "$os" in
	*"Docker Desktop"*) kind="Docker Desktop" ;;
	*Kiri*) kind="Kiri" ;;
	*OrbStack*) kind="OrbStack" ;;
	*) if docker version 2>/dev/null | grep -qi podman; then kind="Podman (docker CLI)"; else kind="Docker Engine"; fi ;;
	esac
	E_DETAIL="$kind $sv, context ${ctx:-default}"
	cv=$(with_timeout 15 docker compose version --short 2>/dev/null | version_of)
	if [ -n "$cv" ]; then
		E_COMPOSE="docker compose"; E_COMPOSE_VER=$cv
	elif has docker-compose; then
		cv=$(docker-compose version --short 2>/dev/null | version_of)
		if ver_ge "${cv:-0}" 2; then
			E_COMPOSE="docker-compose"; E_COMPOSE_VER=$cv
		else
			E_PART=compose; E_PROBLEM="docker-compose $cv is Compose v1; the app needs Compose v2"; E_KEY=compose
			return 2
		fi
	else
		E_PART=compose; E_PROBLEM="docker compose (Compose v2) is not installed"; E_KEY=compose
		[ "$PLATFORM" = macos ] && E_FIX="install Docker Desktop (brew install --cask docker), or: brew install docker-compose"
		return 2
	fi
	# The Dockerfile uses RUN --mount=type=cache, which needs BuildKit (buildx).
	docker buildx version >/dev/null 2>&1 || E_BUILDX=0
	return 0
}

probe_podman() {
	reset_probe
	E_NAME=Podman
	has podman || return 1
	ver=$(podman --version 2>/dev/null | version_of)
	if ! mem=$(with_timeout 20 podman info --format '{{.Host.MemTotal}}' 2>&1) || ! printf '%s' "$mem" | grep -Eq '^[0-9]+$'; then
		if [ "$PLATFORM" = macos ]; then
			E_PROBLEM="Podman $ver is installed, its machine is not running"; E_KEY=podman-machine
		else
			E_PROBLEM="podman info fails: $(printf '%s\n' "$mem" | grep -v '^[[:space:]]*$' | tail -n 1)"
			E_FIX="podman system migrate; podman info   (see the error above)"
		fi
		return 2
	fi
	E_MEM=$mem
	E_DETAIL="Podman $ver"
	cv=$(with_timeout 20 podman compose version 2>/dev/null | version_of)
	if [ -z "$cv" ]; then
		E_PART=compose; E_PROBLEM="podman compose has no provider (docker-compose or podman-compose)"; E_KEY=podman
		return 2
	fi
	E_COMPOSE="podman compose"; E_COMPOSE_VER=$cv
	return 0
}

ENGINE_OK=0
COMPOSE_CMD=
ENGINE_USED=

check_engine() {
	heading "Container engine (the demo: Postgres, the server and the web app)"
	if [ "$ENGINE" = auto ]; then candidates="kiri docker podman"; else candidates=$ENGINE; fi

	found=0; broken_report=""
	B_NAME=; B_PART=; B_PROBLEM=; B_KEY=; B_FIX=
	for e in $candidates; do
		"probe_$e"; r=$?
		if [ $r = 0 ]; then
			ENGINE_OK=1; ENGINE_USED=$e; COMPOSE_CMD=$E_COMPOSE
			ok engine "$E_DETAIL"
			ok compose "$E_COMPOSE $E_COMPOSE_VER"
			if [ "$e" = kiri ] && ! has kiri; then
				warn_manual "kiri on PATH" "kiri is at $KIRI_BIN" "export PATH=\"\$HOME/.kiri/bin:\$PATH\"   (or: kiri setup)"
			fi
			if [ "$E_BUILDX" = 0 ]; then
				warn buildx "docker buildx is missing; the image build needs BuildKit" buildx
			fi
			if [ -n "$E_MEM" ] && [ "$E_MEM" -gt 0 ] 2>/dev/null; then
				gib=$(((E_MEM + 536870912) / 1073741824))
				if [ "$E_MEM" -lt $((MEM_MIN_GIB * 1073741824 - 268435456)) ]; then
					warn_manual memory "the engine has ${gib} GiB; building the Rust image wants ${MEM_MIN_GIB}+ GiB" "give the engine more memory in its settings"
				else
					ok memory "${gib} GiB for containers"
				fi
			fi
			break
		elif [ $r = 2 ]; then
			found=1
			broken_report="$broken_report$e
"
			# Keep the first broken engine's details to report if nothing works.
			if [ -z "$B_NAME" ]; then
				B_NAME=$E_NAME; B_PART=$E_PART; B_PROBLEM=$E_PROBLEM; B_KEY=$E_KEY; B_FIX=$E_FIX
			fi
		fi
	done

	if [ "$ENGINE_OK" = 0 ]; then
		if [ "$found" = 1 ]; then
			# A probe that names its own fix knows --install cannot do it.
			if [ -n "$B_FIX" ]; then miss_manual "$B_PART" "$B_PROBLEM" "$B_FIX"
			else miss "$B_PART" "$B_PROBLEM" "$B_KEY"; fi
		else
			engine_missing
		fi
	elif [ -n "$broken_report" ]; then
		for b in $broken_report; do note "($b is installed but does not work; $ENGINE_USED is used)"; done
	fi
}

engine_missing() {
	case "$ENGINE" in
	kiri) miss_manual engine "Kiri is not installed" "install the Kiri app, then run: kiri setup" ;;
	podman) miss engine "Podman is not installed" podman ;;
	*)
		if [ "$ENGINE" = auto ]; then what="no container engine (Kiri, Docker or Podman)"; else what="Docker is not installed"; fi
		if [ "$PLATFORM" = macos ]; then
			miss engine "$what" docker
			note "or: install the Kiri app; or: brew install podman podman-compose"
		else
			miss engine "$what" docker
			note "or Podman: $(fix_for podman)"
		fi
		;;
	esac
}

check_host() {
	heading "This machine"
	ok system "$PLATFORM_NAME"
	free_kib=$(df -Pk "$SCRIPT_DIR" 2>/dev/null | awk 'NR == 2 { print $4 }')
	if [ -n "$free_kib" ]; then
		free_gib=$((free_kib / 1048576))
		if [ "$free_gib" -lt "$DISK_MIN_GIB" ]; then
			warn_manual disk "${free_gib} GiB free; images and the Rust build need ${DISK_MIN_GIB}+ GiB" "free some disk space"
		else
			ok disk "${free_gib} GiB free"
		fi
	fi
	user=
	if [ "$PLATFORM" = macos ] && has lsof; then
		user=$(lsof -nP -iTCP:"$DEMO_PORT" -sTCP:LISTEN 2>/dev/null | awk 'NR == 2 { print $1 " (pid " $2 ")" }')
	elif has ss; then
		l=$(ss -ltnpH "sport = :$DEMO_PORT" 2>/dev/null | head -n 1)
		if [ -n "$l" ]; then
			user=$(printf '%s' "$l" | sed -n 's/.*users:(("\([^"]*\)",pid=\([0-9]*\).*/\1 (pid \2)/p')
			[ -n "$user" ] || user="a process"
		fi
	elif has netstat; then
		netstat -ltn 2>/dev/null | awk '{ print $4 }' | grep -Eq "[:.]$DEMO_PORT\$" && user="a process"
	fi
	if [ -n "$user" ]; then
		warn_manual "port $DEMO_PORT" "in use by $user; the demo listens on $DEMO_PORT" "stop it (or crew-juggle is already running: ${COMPOSE_CMD:-docker compose} ps)"
	else
		ok "port $DEMO_PORT" "free"
	fi
}

# -------- Development tools --------

check_dev() {
	heading "Development tools (--dev)"

	if [ "$PLATFORM" = macos ]; then
		if [ "$CLT" = 1 ]; then ok "Xcode CLT" "$(xcode-select -p)"
		else miss_manual "Xcode CLT" "the Command Line Tools are not installed (git, make, cc)" "xcode-select --install"; fi
	fi

	if real_tool git; then ok git "$(git --version | version_of)"
	elif [ "$PLATFORM" = linux ]; then miss git "not installed" git
	elif [ "$CLT" = 1 ]; then miss git "not installed" git; fi

	if real_tool make; then
		mv=$(make --version 2>/dev/null | first_line)
		case "$mv" in *GNU*) ok make "$(echo "$mv" | version_of) (GNU)" ;; *) miss make "make is not GNU make: $mv" make ;; esac
	elif [ "$PLATFORM" = linux ]; then miss make "not installed" make; fi

	if [ "$PLATFORM" = linux ]; then
		if has cc || has gcc || has clang; then
			c=$(command -v cc || command -v gcc || command -v clang)
			ok "C compiler" "$($c --version 2>/dev/null | first_line)"
		else
			miss "C compiler" "no cc, gcc or clang (Rust links with it)" cc
		fi
	fi

	if has cmake; then ok cmake "$(cmake --version | version_of)"
	else warn cmake "not installed; some native crates build faster or only with it" cmake; fi

	# Rust
	if ! has rustup && [ -x "$HOME/.cargo/bin/rustup" ]; then PATH="$HOME/.cargo/bin:$PATH"; export PATH; RUSTUP_NOT_ON_PATH=1; fi
	if has rustup; then
		ok rustup "$(rustup_q --version 2>/dev/null | version_of)"
		[ -n "${RUSTUP_NOT_ON_PATH:-}" ] && warn_manual "cargo on PATH" "$HOME/.cargo/bin is not on PATH" ". \"\$HOME/.cargo/env\"   (add it to your shell profile)"
		if rustup_q toolchain list 2>/dev/null | awk -v t="$RUST_CHANNEL-" 'index($0, t) == 1 { f = 1 } END { exit !f }'; then
			ok "Rust $RUST_CHANNEL" "installed (rust-toolchain.toml)"
		else
			miss "Rust $RUST_CHANNEL" "the toolchain of rust-toolchain.toml is not installed" toolchain
		fi
	elif has cargo; then
		miss rustup "cargo $(cargo --version | version_of) is there, but without rustup; the project pins Rust $RUST_CHANNEL" rust
	else
		miss rust "Rust (rustup) is not installed" rust
	fi

	# protoc, with the well-known types (google/protobuf/*.proto)
	if has protoc; then
		pv=$(protoc --version 2>/dev/null | version_of)
		tmp=$(mktemp -d 2>/dev/null || mktemp -d -t cj)
		printf 'syntax = "proto3";\nimport "google/protobuf/timestamp.proto";\nmessage T { google.protobuf.Timestamp t = 1; }\n' >"$tmp/t.proto"
		if protoc -I"$tmp" --descriptor_set_out="$tmp/t.pb" "$tmp/t.proto" >/dev/null 2>&1; then
			ok protoc "$pv, with the well-known types"
		else
			miss protoc "protoc $pv cannot find google/protobuf/*.proto (the well-known types)" protoc
		fi
		rm -rf "$tmp"
	else
		miss protoc "not installed (gears crates compile .proto files)" protoc
	fi

	# Node
	if has node; then
		nv=$(node --version 2>/dev/null | version_of)
		if ver_ge "$nv" "$NODE_MIN"; then ok node "$nv"
		else miss node "$nv; the web app needs Node $NODE_MIN+" node; fi
		if has npm; then ok npm "$(npm --version 2>/dev/null | version_of)"
		else miss npm "not installed" node; fi
	else
		miss node "not installed (the web app needs Node $NODE_MIN+)" node
	fi

	# Python (the e2e suites)
	if real_tool python3; then
		pyv=$(python3 --version 2>&1 | version_of)
		if ver_ge "$pyv" "$PYTHON_MIN"; then ok python3 "$pyv"
		else miss python3 "$pyv; the e2e suites need Python $PYTHON_MIN+" python; fi
		if python3 -c 'import venv, ensurepip' >/dev/null 2>&1; then ok "python3 venv" "works"
		else miss "python3 venv" "python3 -m venv will fail (no ensurepip)" venv; fi
	elif [ "$PLATFORM" = linux ] || [ "$CLT" = 1 ]; then
		miss python3 "not installed (the e2e suites need it)" python
	fi

	# make e2e calls the docker CLI. make test-integration uses testcontainers,
	# which ignores docker contexts: it takes DOCKER_HOST or a default socket.
	if [ "$ENGINE_OK" = 1 ]; then
		if [ "$ENGINE_USED" = docker ] || { has docker && with_timeout 20 docker info >/dev/null 2>&1; }; then
			ok "docker CLI" "reaches an engine (make e2e uses it)"
		elif [ "$ENGINE_USED" = podman ]; then
			warn_manual "docker CLI" "make e2e calls docker" "install podman-docker (Linux) or the docker CLI pointed at Podman's socket"
		else
			warn_manual "docker CLI" "make e2e calls docker" "kiri setup --use   (puts Kiri's docker on PATH and selects its context)"
		fi
		sock=
		for s_ in /var/run/docker.sock "$HOME/.docker/run/docker.sock" "$HOME/.docker/desktop/docker.sock"; do
			if [ -S "$s_" ]; then sock=$s_; break; fi
		done
		if [ -n "${DOCKER_HOST:-}" ]; then
			ok testcontainers "DOCKER_HOST=$DOCKER_HOST (make test-integration)"
		elif [ -n "$sock" ]; then
			ok testcontainers "$sock (make test-integration)"
		else
			ep=
			if [ "$ENGINE_USED" = podman ]; then
				ep=$(with_timeout 15 podman info --format '{{.Host.RemoteSocket.Path}}' 2>/dev/null)
				case "$ep" in /*) ep="unix://$ep" ;; esac
			elif has docker; then
				ep=$(with_timeout 15 docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null)
			fi
			warn_manual testcontainers "make test-integration finds no Docker socket (it ignores docker contexts)" "export DOCKER_HOST=${ep:-<your engine socket>}"
		fi
	fi
}

# -------- Install --------

# pkg_available NAME: the package manager knows NAME.
pkg_available() {
	case "$PM" in
	brew) return 0 ;;
	apt-get) apt-cache show "$1" >/dev/null 2>&1 ;;
	dnf) dnf -q info "$1" >/dev/null 2>&1 ;;
	pacman) pacman -Si "$1" >/dev/null 2>&1 ;;
	zypper) zypper -q info "$1" 2>/dev/null | grep -q "^Name *: *$1" ;;
	apk) [ -n "$(apk search -x "$1" 2>/dev/null)" ] ;;
	*) return 1 ;;
	esac
}

# Whether the package lists are there to say what is available.
pkg_lists_ready() {
	case "$PM" in
	apt-get) ls /var/lib/apt/lists/*_Packages* >/dev/null 2>&1 ;;
	*) return 0 ;;
	esac
}

# resolve_pkgs GROUPS sets RESOLVED to the first available package of each a|b
# group; a group with no available package is left out and named in SKIPPED.
resolve_pkgs() {
	out=; SKIPPED=
	for group in $1; do
		case "$group" in
		*"|"*)
			pick=
			for cand in $(echo "$group" | tr '|' ' '); do
				if pkg_available "$cand"; then pick=$cand; break; fi
			done
			if [ -z "$pick" ]; then
				if pkg_lists_ready; then SKIPPED="$SKIPPED $group"; continue; fi
				pick=${group%%|*}
			fi
			out="$out $pick" ;;
		*) out="$out $group" ;;
		esac
	done
	RESOLVED=$(echo "$out" | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' ' | sed 's/ *$//')
}

# Node major the package manager would install, or empty.
pm_node_major() {
	case "$PM" in
	apt-get) apt-cache policy nodejs 2>/dev/null | awk '/Candidate:/ { print $2 }' | sed 's/^[0-9]*://' | cut -d. -f1 ;;
	apk) apk search -x nodejs 2>/dev/null | sed -n 's/^nodejs-\([0-9]*\)\..*/\1/p' | head -n 1 ;;
	pacman) pacman -Si nodejs 2>/dev/null | awk -F: '/^Version/ { gsub(/ /, "", $2); print $2; exit }' | sed 's/^[0-9]*://' | cut -d. -f1 ;;
	dnf) dnf -q info nodejs 2>/dev/null | awk -F: '/^Version/ { gsub(/ /, "", $2); print $2; exit }' | cut -d. -f1 ;;
	*) echo "" ;;
	esac
}

confirm() {
	[ "$YES" = 1 ] && return 0
	if ! (: </dev/tty) 2>/dev/null; then
		echo "Not run: no terminal to ask on. Run again with --yes to install without asking." >&2
		return 1
	fi
	printf '%s [y/N] ' "$1"
	read -r answer </dev/tty || return 1
	case "$answer" in y | Y | yes | YES) return 0 ;; *) return 1 ;; esac
}

run_install() {
	keys=$TO_INSTALL
	[ -n "$(echo "$keys" | tr -d ' ')" ] || return 0

	heading "Install"
	if [ "$PLATFORM" = linux ] && [ -n "$SUDO" ] && ! has sudo; then
		echo "  Installing system packages needs root, and sudo is not installed. Run the fix lines above as root."
		return 1
	fi
	if [ -z "$PM" ]; then
		if [ "$PLATFORM" = macos ]; then
			echo "  Homebrew is needed to install: https://brew.sh. Then run ./install.sh --install again."
		else
			echo "  No supported package manager (apt-get, dnf, pacman, zypper, apk). Use the fix lines above."
		fi
		return 1
	fi

	# The steps, one per line. "@pkgs GROUPS" installs packages (a|b: the first
	# one this system has, picked after the package lists are refreshed);
	# "@wait-docker" waits for Docker Desktop to answer. Anything else is a command.
	CMDS=""
	add() { CMDS="$CMDS$1
"; }
	dev_pkgs=""; engine_pkgs=""
	need_curl=0; rust_after=0; node_source=0; post=""
	for k in $keys; do
		case "$k" in
		rust)
			if [ "$PLATFORM" = linux ] && ! has curl; then need_curl=1; fi
			rust_after=1 ;;
		toolchain) rust_after=1 ;;
		docker-start | docker-group | podman-machine) post="$post $k" ;;
		node)
			case "$(node_plan)" in
			nodesource) node_source=1; has curl || need_curl=1 ;;
			manual) manual "$(node_manual_hint)" ;;
			*) dev_pkgs="$dev_pkgs $(pkgs_for node)" ;;
			esac ;;
		docker)
			if [ "$PM" = brew ]; then add "brew install --cask docker"
			else engine_pkgs="$engine_pkgs $(pkgs_for docker)"; fi
			post="$post docker-start"
			# Linux: let this user reach the new daemon without sudo.
			[ "$PLATFORM" = linux ] && [ -n "$SUDO" ] && post="$post docker-group" ;;
		podman)
			engine_pkgs="$engine_pkgs $(pkgs_for podman)"
			[ "$PLATFORM" = macos ] && post="$post podman-machine" ;;
		compose | buildx) engine_pkgs="$engine_pkgs $(pkgs_for "$k")" ;;
		*) dev_pkgs="$dev_pkgs $(pkgs_for "$k")" ;;
		esac
	done
	[ "$need_curl" = 1 ] && dev_pkgs="$(pkgs_for curl) $dev_pkgs"

	pre=""
	if [ -n "$(echo "$dev_pkgs$engine_pkgs" | tr -d ' ')" ] || [ "$node_source" = 1 ]; then
		case "$PM" in
		apt-get) pre="${SUDO}apt-get update" ;;
		apk) pre="${SUDO}apk update" ;;
		esac
	fi
	head=""
	[ -n "$pre" ] && head="$pre
"
	# Separate commands: a package the engine needs and this system lacks must
	# not stop the development tools from installing, and the other way round.
	[ -n "$(echo "$dev_pkgs" | tr -d ' ')" ] && head="$head@pkgs $dev_pkgs
"
	[ -n "$(echo "$engine_pkgs" | tr -d ' ')" ] && head="$head@pkgs $engine_pkgs
"
	CMDS="$head$CMDS"
	[ "$node_source" = 1 ] && add "$(node_source_cmd)"
	if [ "$rust_after" = 1 ]; then
		if has rustup || [ -x "$HOME/.cargo/bin/rustup" ]; then add "rustup toolchain install"
		else add "$RUSTUP_SH"; add "\$HOME/.cargo/bin/rustup toolchain install"; fi
	fi
	for p in $(echo "$post" | tr ' ' '\n' | awk 'NF && !seen[$0]++'); do
		case "$p" in
		docker-start)
			if [ "$PLATFORM" = macos ]; then add "open -a Docker"; add "@wait-docker"
			elif [ -n "$(docker_start_cmd)" ]; then add "$(docker_start_cmd)"
			else manual "start the Docker daemon: ${SUDO}dockerd   (no systemd or OpenRC here)"; fi ;;
		docker-group) add "${SUDO}usermod -aG docker $(id -un)" ;;
		podman-machine) add "podman machine init || true"; add "podman machine start" ;;
		esac
	done

	if [ -z "$(printf '%s' "$CMDS" | tr -d ' \n')" ]; then
		echo "  Nothing here can be installed automatically. Do it yourself:"
		printf '%s' "$MANUAL_STEPS" | sed '/^$/d; s/^/    /'
		return 3
	fi
	echo "  These commands will run:"
	printf '%s' "$CMDS" | while IFS= read -r c; do
		case "$c" in
		'') ;;
		@pkgs*) echo "    $(pm_install_cmd)$(echo "${c#@pkgs}" | tr -s ' ')" ;;
		@wait-docker) echo "    (wait until Docker Desktop answers)" ;;
		*) echo "    $c" ;;
		esac
	done
	if printf '%s' "$CMDS" | grep '^@pkgs' | grep -q '|'; then echo "  (a|b: the first of them this system has)"; fi
	[ -n "$MANUAL_STEPS" ] && { echo "  Not done by --install (do it yourself):"; printf '%s' "$MANUAL_STEPS" | sed '/^$/d; s/^/    /'; }
	confirm "  Run them?" || { echo "  Nothing installed."; return 3; }

	failed=0
	old_ifs=$IFS
	IFS='
'
	for c in $CMDS; do
		IFS=$old_ifs
		case "$c" in
		@pkgs*)
			resolve_pkgs "${c#@pkgs}"; list=$RESOLVED
			if [ -n "$SKIPPED" ]; then
				for g in $SKIPPED; do printf '%s  skipped: no package %s here%s\n' "$C_WARN" "$(echo "$g" | sed 's/|/ or /g')" "$C_OFF"; done
				failed=1
			fi
			[ -n "$list" ] && { run_now "$(pm_install_cmd) $list" || failed=1; } ;;
		@wait-docker) wait_for_docker || failed=1 ;;
		*) run_now "$c" || failed=1 ;;
		esac
		IFS='
'
	done
	IFS=$old_ifs
	case " $post " in *" docker-group "*) echo "  You were added to the docker group: log out and in again (or run: newgrp docker)." ;; esac
	return $failed
}

wait_for_docker() {
	printf '%s$ (waiting up to 2 minutes for Docker Desktop)%s\n' "$C_DIM" "$C_OFF"
	i=0
	while [ $i -lt 120 ]; do
		has docker && docker info >/dev/null 2>&1 && return 0
		sleep 3; i=$((i + 3))
	done
	echo "  Docker Desktop did not answer yet; finish its first-start dialog, then run ./install.sh again."
	return 1
}

run_now() {
	printf '%s$ %s%s\n' "$C_DIM" "$1" "$C_OFF"
	sh -c "$1"
	rc=$?
	[ $rc = 0 ] || printf '%s  failed (exit %s): %s%s\n' "$C_MISS" "$rc" "$1" "$C_OFF"
	return $rc
}

# -------- Main --------

printf '%screw-juggle prerequisites%s  %s(%s%s)%s\n' "$C_BOLD" "$C_OFF" "$C_DIM" \
	"$([ "$DEV" = 1 ] && echo "run + dev" || echo "run")" \
	"$([ -n "${CJ_AFTER_INSTALL:-}" ] && echo ", after install")" "$C_OFF"

check_engine
check_host
[ "$DEV" = 1 ] && check_dev

if [ "$INSTALL" = 1 ] && [ -z "${CJ_AFTER_INSTALL:-}" ] && [ -n "$(echo "$TO_INSTALL" | tr -d ' ')" ]; then
	run_install
	if [ $? = 3 ]; then :; else
	# Check again, with what was just installed on PATH.
	# shellcheck disable=SC1091
	[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
	echo
	# shellcheck disable=SC2086
	CJ_AFTER_INSTALL=1 exec sh "$SCRIPT_DIR/install.sh" $ARGS_NO_INSTALL
	fi
fi

heading "Summary"
if [ "$N_MISS" -gt 0 ]; then
	printf '  %s%d missing%s, %d warning(s).' "$C_MISS" "$N_MISS" "$C_OFF" "$N_WARN"
	if [ "$INSTALL" = 0 ] && [ -z "${CJ_AFTER_INSTALL:-}" ] && [ -n "$(echo "$TO_INSTALL" | tr -d ' ')" ]; then
		printf ' Install them: ./install.sh%s --install\n' "$ARGS_NO_INSTALL"
	else
		printf ' See the fix lines above.\n'
	fi
	exit 1
fi
printf '  %sReady%s' "$C_OK" "$C_OFF"
[ "$N_WARN" -gt 0 ] && printf ' (%d warning(s))' "$N_WARN"
printf '.\n'
echo "  Start the demo:  $COMPOSE_CMD up   then open http://localhost:$DEMO_PORT"
if [ "$COMPOSE_CMD" != "docker compose" ] && has make; then
	echo "  With make:       make run COMPOSE=\"$COMPOSE_CMD\""
fi
if [ "$DEV" = 1 ]; then
	echo "  Develop:         make help; make ci runs what CI runs"
else
	echo "  To develop too:  ./install.sh --dev"
fi
exit 0
