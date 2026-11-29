#!/usr/bin/env bash
# Prepend persistent open-source toolchains and ensure writable NIMBLE_DIR.
# Safe to source multiple times (`source scripts/env_toolchains.sh`).

_nf_tc_root="${NF_TOOLCHAIN_ROOT:-/home/nimFactory/.cache/toolchains}"
for _nf_bin in \
  "${_nf_tc_root}/nim-2.4.2/bin" \
  "${_nf_tc_root}/go/bin" \
  "${_nf_tc_root}/node/bin" \
  "${_nf_tc_root}/sysroot/usr/bin"; do
  if [ -d "$_nf_bin" ]; then
    case ":${PATH:-}:" in
      *":${_nf_bin}:"*) ;;
      *) export PATH="${_nf_bin}:${PATH:-}" ;;
    esac
  fi
done
unset _nf_tc_root _nf_bin

if [ -z "${NIMBLE_DIR:-}" ]; then
  _nf_has_home_nimagent=0
  for _nf_pkg in "${HOME:-}/.nimble/pkgs2"/nimagent-*; do
    if [ -e "$_nf_pkg" ]; then
      _nf_has_home_nimagent=1
      break
    fi
  done
  unset _nf_pkg
  if [ "$_nf_has_home_nimagent" -eq 0 ] && [ -d "/home/nimFactory/.cache/nimble/pkgs2" ]; then
    export NIMBLE_DIR="/home/nimFactory/.cache/nimble"
  elif [ -d "${HOME:-}/.nimble" ] && [ -w "${HOME:-}/.nimble" ]; then
    :
  elif [ -n "${HOME:-}" ] && [ -w "${HOME:-}" ]; then
    :
  else
    export NIMBLE_DIR="/home/nimFactory/.cache/nimble"
  fi
  unset _nf_has_home_nimagent
fi

if [ -n "${NIMBLE_DIR:-}" ]; then
  mkdir -p "$NIMBLE_DIR" 2>/dev/null || true
  export NIMBLE_DIR
fi
