#!/usr/bin/env bash
# Despliegue de oxid_fenix al VPS.
#
#   ./deploy.sh               compila, sube e instala (pregunta si correr migrate)
#   ./deploy.sh --sin-prepare se salta `cargo sqlx prepare` (no toca la base local)
#   ./deploy.sh --rollback    restaura los binarios del despliegue anterior
#
# Requiere el alias `fenix` en ~/.ssh/config. En el VPS se pide la contraseña de sudo.
set -euo pipefail

HOST=fenix
BIN_DIR=/opt/oxid-fenix/bin
PREV_DIR=/opt/oxid-fenix/bin.prev
ENV_FILE=/etc/oxid-fenix/oxid-fenix.env
SERVICIO=oxid-fenix
BINS=(oxid_fenix migrate seeds)

cd "$(dirname "$0")"

paso() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

if [[ "${1:-}" == "--rollback" ]]; then
    paso "Restaurando binarios anteriores en $HOST"
    ssh -t "$HOST" "set -e
        sudo test -d $PREV_DIR || { echo 'No hay respaldo en $PREV_DIR'; exit 1; }
        sudo systemctl stop $SERVICIO
        sudo rm -rf $BIN_DIR && sudo cp -a $PREV_DIR $BIN_DIR
        sudo systemctl start $SERVICIO
        sleep 2
        sudo systemctl is-active $SERVICIO
        sudo journalctl -u $SERVICIO -n 20 --no-pager"
    echo "Ojo: el rollback no revierte migraciones."
    exit 0
fi

if [[ "${1:-}" != "--sin-prepare" ]]; then
    paso "Actualizando caché de consultas (.sqlx)"
    cargo sqlx prepare -- --bins
    if [[ -n "$(git status --porcelain .sqlx)" ]]; then
        echo "Aviso: .sqlx cambió. Acuérdate de hacer commit de esos archivos."
    fi
fi

paso "Compilando en release"
SQLX_OFFLINE=true cargo build --release --bins

MIGRAR=no
read -rp $'\n¿Correr migrate en producción antes de arrancar? [s/N] ' resp
[[ "$resp" =~ ^[sS]$ ]] && MIGRAR=si

paso "Subiendo binarios a $HOST:/tmp/"
scp "${BINS[@]/#/target/release/}" "$HOST:/tmp/"

TMP_BINS="${BINS[*]/#//tmp/}"

paso "Instalando en $HOST (migrate: $MIGRAR)"
ssh -t "$HOST" "set -e
    sudo rm -rf $PREV_DIR && sudo cp -a $BIN_DIR $PREV_DIR
    sudo systemctl stop $SERVICIO
    sudo install -o oxid -g oxid -m 755 $TMP_BINS $BIN_DIR/
    rm -f $TMP_BINS
    if [ $MIGRAR = si ]; then
        sudo -u oxid bash -c 'set -a; . $ENV_FILE; set +a; $BIN_DIR/migrate'
    fi
    sudo systemctl start $SERVICIO
    sleep 2
    sudo systemctl is-active $SERVICIO
    ls -l $BIN_DIR/
    sudo journalctl -u $SERVICIO -n 20 --no-pager"

paso "Listo"
