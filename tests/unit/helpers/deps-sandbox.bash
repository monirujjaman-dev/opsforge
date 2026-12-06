# Sandbox for testing core/deps.sh and install.sh without touching the system.
# PATH holds only: $STUBS (fake curl, apt-get, dnf, sudo, uname, systemctl...),
# $TOOLS (where tools get "installed") and $SYS (links to basic utilities).
# Fake downloads are served from $FIX by URL basename. Every stub call is
# appended to $CALLS.

deps_sandbox_setup() {
  ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
  TEST_TMP="$(mktemp -d)"
  STUBS="$TEST_TMP/stubs"; TOOLS="$TEST_TMP/tools"; SYS="$TEST_TMP/sys"; FIX="$TEST_TMP/fix"
  CALLS="$TEST_TMP/calls"
  mkdir -p "$STUBS" "$TOOLS" "$SYS" "$FIX"; : > "$CALLS"
  export TEST_TMP STUBS TOOLS FIX CALLS
  local u p
  for u in bash sh env awk sed grep sha256sum tar gzip mktemp rm mkdir find head tail cut install \
           cat chmod basename dirname id tr cp mv ln sort wc touch ls python3 printf tee date readlink; do
    p="$(PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin command -v "$u")" && ln -s "$p" "$SYS/$u"
  done
  ORIG_PATH="$PATH"
  export PATH="$STUBS:$TOOLS:$SYS"
  export OPFORGE_TOOLS_BIN_DIR="$TOOLS"
  export OPFORGE_OS_RELEASE="$TEST_TMP/os-release"
  export OPFORGE_APT_KEYRINGS="$TEST_TMP/keyrings" OPFORGE_APT_SOURCES="$TEST_TMP/sources"
  mkdir -p "$OPFORGE_APT_KEYRINGS" "$OPFORGE_APT_SOURCES"
  export UNAME_M=x86_64
  os_release ubuntu debian

  stub uname 'case "${1:-}" in -m) echo "$UNAME_M" ;; *) echo Linux ;; esac'
  # sudo is transparent (not logged), so the calls look the same as root or not.
  printf '#!/usr/bin/env bash\n[[ "$1" == -- ]] && shift\nexec "$@"\n' > "$STUBS/sudo"; chmod +x "$STUBS/sudo"
  stub systemctl ':'
  stub gpg 'cat > "${@: -1}"'
  # curl [opts] URL, with -o FILE or to stdout.
  stub curl 'out=""; url=""
while (($#)); do case "$1" in -o) out="$2"; shift ;; -*) ;; *) url="$1" ;; esac; shift; done
f="$FIX/${url##*/}"
[[ -f "$f" ]] || { echo "curl: (22) 404 $url" >&2; exit 22; }
if [[ -n "$out" ]]; then cp "$f" "$out"; else cat "$f"; fi'
  # Package managers "install" a package by creating a stub of its command.
  local pm='for a in "$@"; do case "$a" in
  jq|git|curl) printf "#!/usr/bin/env bash\necho %s 1.0\n" "$a" > "$TOOLS/$a"; chmod +x "$TOOLS/$a" ;;
  util-linux) printf "#!/usr/bin/env bash\necho flock from util-linux 2.39\n" > "$TOOLS/flock"; chmod +x "$TOOLS/flock" ;;
  caddy) printf "#!/usr/bin/env bash\necho v2.10.0 h1:abc\n" > "$TOOLS/caddy"; chmod +x "$TOOLS/caddy" ;;
  docker-ce) printf "#!/usr/bin/env bash\necho Docker version 29.0.0\n" > "$TOOLS/docker"; chmod +x "$TOOLS/docker" ;;
esac; done'
  stub apt-get "$pm"
  stub dnf "$pm"
}

deps_sandbox_teardown() { export PATH="$ORIG_PATH"; rm -rf "$TEST_TMP"; }

# stub NAME BODY: a command that logs its arguments to $CALLS, then runs BODY.
stub() {
  printf '#!/usr/bin/env bash\necho "%s $*" >> "$CALLS"\n%s\n' "$1" "$2" > "$STUBS/$1"
  chmod +x "$STUBS/$1"
}

os_release() { printf 'ID=%s\nID_LIKE="%s"\n' "$1" "${2:-}" > "$OPFORGE_OS_RELEASE"; }

# fake_tool NAME VERSION_LINE [DIR]: an already installed tool.
fake_tool() {
  printf '#!/usr/bin/env bash\necho "%s"\n' "$2" > "${3:-$TOOLS}/$1"; chmod +x "${3:-$TOOLS}/$1"
}

sha() { sha256sum "$1" | awk '{print $1}'; }

# Release assets for gum (tarball + checksums.txt) for one arch name.
gum_release() {
  local tarch="$1" name d
  name="gum_0.17.0_Linux_${tarch}"
  d="$TEST_TMP/build/$name"; mkdir -p "$d"
  printf '#!/usr/bin/env bash\necho "gum version v0.17.0"\n' > "$d/gum"; chmod +x "$d/gum"
  tar -czf "$FIX/$name.tar.gz" -C "$TEST_TMP/build" "$name"
  printf '%s  %s\n' "$(sha "$FIX/$name.tar.gz")" "$name.tar.gz" >> "$FIX/checksums.txt"
}

# Release assets for yq: binary, checksums (many hash columns) and their order.
yq_release() {
  local arch="$1"
  printf '#!/usr/bin/env bash\necho "yq (https://github.com/mikefarah/yq/) version v4.45.4"\n' > "$FIX/yq_linux_$arch"
  printf 'MD5\nSHA-1\nSHA-256\nSHA-512\n' > "$FIX/checksums_hashes_order"
  printf 'yq_linux_%s  %s %s %s %s\n' "$arch" md5x sha1x "$(sha "$FIX/yq_linux_$arch")" sha512x >> "$FIX/checksums"
}

docker_script() {
  printf 'printf "#!/usr/bin/env bash\\necho Docker version 29.0.0\\n" > "$TOOLS/docker"; chmod +x "$TOOLS/docker"\n' > "$FIX/get.docker.com"
}

caddy_repo() { echo key > "$FIX/gpg.key"; echo 'deb https://dl.cloudsmith.io/caddy stable main' > "$FIX/debian.deb.txt"; }
