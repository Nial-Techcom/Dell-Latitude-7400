#!/usr/bin/env bash
set -Eeuo pipefail

fail() {
  printf 'Erreur : %s\n' "$*" >&2
  exit 1
}

if [[ "$EUID" -ne 0 ]]; then
  fail "Lance le script avec : sudo bash installation.sh"
fi

TARGET_USER="${SUDO_USER:-}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" ]] || ! id "$TARGET_USER" >/dev/null 2>&1; then
  fail "Lance ce script depuis ton compte normal avec sudo."
fi

[[ -r /etc/os-release ]] || fail "Impossible d’identifier Debian."
# shellcheck disable=SC1091
source /etc/os-release
[[ "${ID:-}" == "debian" && "${VERSION_CODENAME:-}" == "trixie" ]]   || fail "Ce script est prévu uniquement pour Debian 13 (Trixie)."

[[ "$(dpkg --print-architecture)" == "amd64" ]]   || fail "Ce script est prévu pour Debian 13 en architecture amd64."

MODEL="$(cat /sys/class/dmi/id/product_name 2>/dev/null || true)"
[[ "$MODEL" == "Latitude 7400" ]]   || fail "Le modèle détecté est « ${MODEL:-inconnu} », pas un Latitude 7400."

READER_FOUND=0
for vendor_file in /sys/bus/usb/devices/*/idVendor; do
  [[ -r "$vendor_file" ]] || continue
  product_file="${vendor_file%idVendor}idProduct"
  [[ -r "$product_file" ]] || continue
  vendor="$(<"$vendor_file")"
  product="$(<"$product_file")"
  if [[ "${vendor,,}" == "0a5c" && "${product,,}" == "5843" ]]; then
    READER_FOUND=1
    break
  fi
done
[[ "$READER_FOUND" -eq 1 ]]   || fail "Le lecteur Broadcom attendu (USB 0a5c:5843) n’a pas été détecté."

cat <<'NOTICE'
Ce script va installer des outils de compilation, fprintd et son module PAM.
Il téléchargera le pilote Broadcom OEM et construira une version de libfprint
adaptée à la version Debian présente.

Les bibliothèques personnalisées seront conservées sous /opt. Le script ne
remplacera pas les bibliothèques Debian, ne bloquera pas les paquets et
n’ajoutera pas de dépôt APT. Il préparera un lanceur qui revient aux
bibliothèques Debian si les versions changent ou si une dépendance manque.
Dans ce cas, Debian continue de fonctionner, mais le lecteur peut être désactivé
jusqu’à une nouvelle installation adaptée.

Le premier enrôlement peut mettre à jour le micrologiciel du ControlVault.
Branche le PC au secteur et ne l’éteins pas pendant cette opération.
Le script n’enrôlera aucun doigt et n’activera pas PAM.
NOTICE

read -r -p "Tape INSTALLER pour continuer : " answer
[[ "$answer" == "INSTALLER" ]] || { printf 'Installation annulée.\n'; exit 0; }

command -v apt-get >/dev/null 2>&1 || fail "apt-get est introuvable."
apt-get update
apt-get install -y --no-install-recommends git

TOD_REPO="https://gitlab.freedesktop.org/3v1n0/libfprint.git"
BROADCOM_REPO="https://git.launchpad.net/libfprint-2-tod1-broadcom"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

apt-get install -y --no-install-recommends \
  fprintd libpam-fprintd \
  build-essential dpkg-dev meson ninja-build pkg-config \
  gir1.2-gio-2.0-dev gir1.2-gobject-2.0-dev gtk-doc-tools \
  libcairo-dev libgirepository1.0-dev libglib2.0-dev \
  libgudev-1.0-dev libgusb-dev libpixman-1-dev libssl-dev \
  python3 python3-cairo python3-gi systemd-dev umockdev

LIBFPRINT_VERSION="$(dpkg-query -W -f='${Version}' libfprint-2-2)"
FPRINTD_VERSION="$(dpkg-query -W -f='${Version}' fprintd)"
UPSTREAM_VERSION="${LIBFPRINT_VERSION#*:}"
UPSTREAM_VERSION="${UPSTREAM_VERSION%%-*}"
TOD_TAG="v${UPSTREAM_VERSION}+tod1"

if ! git ls-remote --exit-code --tags "$TOD_REPO" "refs/tags/$TOD_TAG" >/dev/null; then
  fail "La version TOD correspondant à libfprint $LIBFPRINT_VERSION est introuvable. La configuration active n’a pas été remplacée."
fi

git clone --depth 1 --branch "$TOD_TAG" "$TOD_REPO" "$WORK_DIR/libfprint"
if ! grep -Fq "version: '$UPSTREAM_VERSION'" "$WORK_DIR/libfprint/meson.build"; then
  fail "La version des sources TOD ne correspond pas au paquet Debian installé."
fi

git clone --depth 1 --branch ubuntu/latest "$BROADCOM_REPO" "$WORK_DIR/broadcom"

MULTIARCH="$(dpkg-architecture -qDEB_HOST_MULTIARCH)"
DRIVER_REVISION="$(git -C "$WORK_DIR/broadcom" rev-parse --short=12 HEAD)"
INSTALL_ROOT="/opt/dell-latitude-7400-fprint"
VERSION_DIR_NAME="${LIBFPRINT_VERSION}-${DRIVER_REVISION}"
FINAL_DIR="$INSTALL_ROOT/$VERSION_DIR_NAME"
STAGING_ROOT="$WORK_DIR/stage"
STAGED_DIR="$STAGING_ROOT$FINAL_DIR"
BUILD_DIR="$WORK_DIR/libfprint/build"

VENDOR_PLUGIN="$WORK_DIR/broadcom/usr/lib/$MULTIARCH/libfprint-2/tod-1/libfprint-2-tod-1-broadcom.so"
VENDOR_RULE="$WORK_DIR/broadcom/lib/udev/rules.d/60-libfprint-2-device-broadcom.rules"
VENDOR_FIRMWARE="$WORK_DIR/broadcom/var/lib/fprint/fw"

[[ -f "$VENDOR_PLUGIN" ]] || fail "Le plugin Broadcom attendu est absent du dépôt OEM."
[[ -f "$VENDOR_RULE" ]] || fail "La règle udev Broadcom attendue est absente du dépôt OEM."
[[ -d "$VENDOR_FIRMWARE" ]] || fail "Les fichiers du micrologiciel Broadcom sont absents du dépôt OEM."

meson setup "$BUILD_DIR" "$WORK_DIR/libfprint" \
  --prefix="$FINAL_DIR" \
  --libdir="lib/$MULTIARCH" \
  -Ddoc=false \
  -Dintrospection=false \
  -Dinstalled-tests=false
meson compile -C "$BUILD_DIR"

DESTDIR="$STAGING_ROOT" meson install -C "$BUILD_DIR"

STAGED_LIBDIR="$STAGED_DIR/lib/$MULTIARCH"
STAGED_PLUGIN="$STAGED_LIBDIR/libfprint-2/tod-1/libfprint-2-tod-1-broadcom.so"
STAGED_TOD_LIBRARY="$STAGED_LIBDIR/libfprint-2-tod.so.1"
STAGED_FPRINT_LIBRARY="$STAGED_LIBDIR/libfprint-2.so.2"

[[ -e "$STAGED_FPRINT_LIBRARY" ]] || fail "La bibliothèque libfprint construite est absente."
[[ -e "$STAGED_TOD_LIBRARY" ]] || fail "La bibliothèque TOD construite est absente."

install -D -m 0644 "$VENDOR_PLUGIN" "$STAGED_PLUGIN"
install -D -m 0644 "$VENDOR_RULE" "$STAGED_DIR/udev-rule"
mkdir -p "$STAGED_DIR/firmware/fw"
cp -a "$VENDOR_FIRMWARE/." "$STAGED_DIR/firmware/fw/"

cat > "$STAGED_DIR/versions.env" <<EOF
EXPECTED_LIBFPRINT_VERSION='$LIBFPRINT_VERSION'
EXPECTED_FPRINTD_VERSION='$FPRINTD_VERSION'
MULTIARCH='$MULTIARCH'
EOF

cat > "$STAGED_DIR/launch-fprintd" <<'LAUNCHER'
#!/bin/sh
set -eu

VERSION_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd -P)
. "$VERSION_DIR/versions.env"

FPRINTD_BIN=""
if command -v dpkg-query >/dev/null 2>&1; then
  FPRINTD_BIN=$(dpkg-query -L fprintd 2>/dev/null | awk '/\/libexec\/fprintd$/ { print; exit }')
fi
if [ -z "$FPRINTD_BIN" ] || [ ! -x "$FPRINTD_BIN" ]; then
  for candidate in /usr/libexec/fprintd /usr/lib/fprintd/fprintd /usr/sbin/fprintd; do
    if [ -x "$candidate" ]; then
      FPRINTD_BIN="$candidate"
      break
    fi
  done
fi
if [ -z "$FPRINTD_BIN" ] || [ ! -x "$FPRINTD_BIN" ]; then
  echo "fprintd n’a pas été trouvé; le service Debian reste inchangé." >&2
  exit 127
fi

CURRENT_LIBFPRINT=$(dpkg-query -W -f='${Version}' libfprint-2-2 2>/dev/null || true)
CURRENT_FPRINTD=$(dpkg-query -W -f='${Version}' fprintd 2>/dev/null || true)
TOD_LIBDIR="$VERSION_DIR/lib/$MULTIARCH"
TOD_LIBRARY="$TOD_LIBDIR/libfprint-2.so.2"
TOD_PLUGIN="$TOD_LIBDIR/libfprint-2/tod-1/libfprint-2-tod-1-broadcom.so"

if [ "$CURRENT_LIBFPRINT" = "$EXPECTED_LIBFPRINT_VERSION" ] \
  && [ "$CURRENT_FPRINTD" = "$EXPECTED_FPRINTD_VERSION" ] \
  && [ -e "$TOD_LIBRARY" ] && [ -e "$TOD_PLUGIN" ]; then
  if library_deps=$(LD_LIBRARY_PATH="$TOD_LIBDIR" ldd "$TOD_LIBRARY" 2>&1) \
    && plugin_deps=$(LD_LIBRARY_PATH="$TOD_LIBDIR" ldd "$TOD_PLUGIN" 2>&1) \
    && ! printf '%s\n%s\n' "$library_deps" "$plugin_deps" | grep -q 'not found'; then
    exec env LD_LIBRARY_PATH="$TOD_LIBDIR" "$FPRINTD_BIN" --no-timeout "$@"
  fi
fi

logger -t dell-latitude-7400-fprint "Versions Debian modifiées ou dépendance absente : démarrage avec libfprint Debian standard."
exec env -u LD_LIBRARY_PATH "$FPRINTD_BIN" "$@"
LAUNCHER
chmod 0755 "$STAGED_DIR/launch-fprintd"

STAGED_LIB_DEPS="$(LD_LIBRARY_PATH="$STAGED_LIBDIR" ldd "$STAGED_FPRINT_LIBRARY" 2>&1 || true)"
STAGED_TOD_DEPS="$(LD_LIBRARY_PATH="$STAGED_LIBDIR" ldd "$STAGED_TOD_LIBRARY" 2>&1 || true)"
STAGED_PLUGIN_DEPS="$(LD_LIBRARY_PATH="$STAGED_LIBDIR" ldd "$STAGED_PLUGIN" 2>&1 || true)"
if printf '%s\n%s\n%s\n' "$STAGED_LIB_DEPS" "$STAGED_TOD_DEPS" "$STAGED_PLUGIN_DEPS" | grep -q 'not found'; then
  fail "Une dépendance du pilote est absente. La configuration active n’a pas été remplacée."
fi

mkdir -p "$INSTALL_ROOT"
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUP_DIR="/var/backups/dell-latitude-7400-fprint/$TIMESTAMP"
mkdir -p "$BACKUP_DIR"

if [[ -e "$FINAL_DIR" ]]; then
  mv "$FINAL_DIR" "$FINAL_DIR.backup-$TIMESTAMP"
fi
mv "$STAGED_DIR" "$FINAL_DIR"

if [[ -L "$INSTALL_ROOT/current" ]]; then
  readlink "$INSTALL_ROOT/current" > "$BACKUP_DIR/previous-current"
fi
ln -s "$VERSION_DIR_NAME" "$INSTALL_ROOT/.current-$$"
mv -Tf "$INSTALL_ROOT/.current-$$" "$INSTALL_ROOT/current"

RULE_PATH="/etc/udev/rules.d/60-dell-latitude-7400-broadcom.rules"
if [[ -e "$RULE_PATH" ]]; then
  cp -a "$RULE_PATH" "$BACKUP_DIR/udev-rule.previous"
fi
install -D -m 0644 "$FINAL_DIR/udev-rule" "$RULE_PATH"

FW_DIR="/var/lib/fprint/fw"
if [[ -d "$FW_DIR" ]]; then
  mkdir -p "$BACKUP_DIR"
  cp -a "$FW_DIR" "$BACKUP_DIR/fw.previous"
fi
mkdir -p "$FW_DIR"
cp -a "$FINAL_DIR/firmware/fw/." "$FW_DIR/"

DROPIN_DIR="/etc/systemd/system/fprintd.service.d"
DROPIN_PATH="$DROPIN_DIR/10-dell-latitude-7400-tod.conf"
if [[ -e "$DROPIN_PATH" ]]; then
  cp -a "$DROPIN_PATH" "$BACKUP_DIR/systemd-dropin.previous"
fi
install -d "$DROPIN_DIR"
printf '[Service]\nExecStart=\nExecStart=%s/current/launch-fprintd\n' "$INSTALL_ROOT" > "$DROPIN_PATH"
chmod 0644 "$DROPIN_PATH"

udevadm control --reload-rules
systemctl daemon-reload

printf '\nInstallation préparée. Aucune empreinte n’a été enregistrée et PAM n’a pas été activé.\n'
printf 'Sauvegardes : %s\n' "$BACKUP_DIR"
printf 'Redémarre fprintd, puis inscris et vérifie ton doigt comme utilisateur normal.\n'
printf 'Après un enrôlement et un test réussis, active PAM avec : sudo pam-auth-update --enable fprintd\n'
