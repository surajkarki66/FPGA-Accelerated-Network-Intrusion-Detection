# Shared helpers for board/*.sh — source this, do not execute.
BOARD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$BOARD_DIR/.." && pwd)"

_source_board_config() {
  local cfg="${BOARD_CONFIG:-$BOARD_DIR/config.env}"
  if [[ ! -f "$cfg" ]]; then
    echo "Missing $cfg — copy board/config.env.example to board/config.env" >&2
    exit 1
  fi
  # shellcheck disable=SC1090
  set -a
  source "$cfg"
  set +a
}

# Vivado project / IP packaging.
load_config_vivado() {
  _source_board_config
  : "${VIVADO_PROJ:?}"
  : "${VIVADO_XPR:=$VIVADO_PROJ/$(basename "$VIVADO_PROJ").xpr}"
  : "${BITSTREAM:=$VIVADO_PROJ/fnn.bit}"
  : "${IP_REPO:=$REPO_ROOT/board/out/ip_repo}"
  : "${FPGA_PART:=xc7z020clg400-1}"  # PYNQ-Z1
  OUT_DIR="${OUT_DIR:-$REPO_ROOT/board/out}"
  mkdir -p "$OUT_DIR"
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "ERROR: required command not found: $1" >&2
    exit 1
  }
}
