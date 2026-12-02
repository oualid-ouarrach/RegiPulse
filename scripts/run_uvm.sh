#!/usr/bin/env bash
set -euo pipefail

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
build_dir=${BUILD_DIR:-"$repo_dir/build/uvm"}
uvm_tag=2020.3.1
uvm_commit=78c06547a2a0a29b3dc9dcafae62b75b2ff61544
rtl_sources=()
while (( $# )) && [[ $1 != -- ]]; do
    rtl_sources+=("$1")
    shift
done
if (( $# )); then shift; fi
if (( ${#rtl_sources[@]} == 0 )); then
    echo 'Usage: run_uvm.sh <ordered RTL sources> [-- <simulation plusargs>]' >&2
    exit 2
fi

mkdir -p "$build_dir"
build_dir=$(cd "$build_dir" && pwd)
uvm_home=${UVM_HOME:-"${UVM_CACHE_DIR:-"$build_dir/uvm-core"}"}
if [[ -z ${UVM_HOME:-} ]]; then
    mkdir -p "$(dirname "$uvm_home")"
    exec 9>"$uvm_home.lock"
    flock 9
    if [[ ! -d $uvm_home/.git ]]; then
        git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$uvm_tag" \
            https://github.com/accellera-official/uvm-core.git "$uvm_home"
    fi
    if [[ $(git -C "$uvm_home" rev-parse HEAD) != "$uvm_commit" ]]; then
        echo "Expected Accellera UVM $uvm_tag ($uvm_commit) in $uvm_home" >&2
        exit 2
    fi
    flock -u 9
    exec 9>&-
fi
if [[ ! -f $uvm_home/src/uvm_pkg.sv ]]; then
    echo 'UVM_HOME must point to the Accellera UVM source root' >&2
    exit 2
fi
uvm_home=$(cd "$uvm_home" && pwd)

verilator=${VERILATOR:-verilator}
uvm_dir="$repo_dir/verification/uvm"
flags=()
sources=()
case ${RP_UVM_TARGET:-smoke} in
    smoke)
        top=rp_uvm_top
        sources=("$uvm_dir/rp_apb_if.sv" "$uvm_dir/rp_apb_pkg.sv"
                 "$uvm_dir/rp_apb_smoke_pkg.sv" "$uvm_dir/rp_uvm_top.sv")
        ;;
    advanced)
        top=rp_advanced_top
        flags=(--coverage-line --coverage-toggle "$uvm_dir/rtl_coverage.vlt")
        sources=("$uvm_dir/rp_control_if.sv" "$uvm_dir/rp_apb_if.sv"
                 "$uvm_dir/rp_axil_if.sv" "$uvm_dir/rp_spi_if.sv"
                 "$uvm_dir/rp_apb_pkg.sv" "$uvm_dir/rp_axil_pkg.sv"
                 "$uvm_dir/rp_spi_pkg.sv" "$uvm_dir/rp_model_pkg.sv"
                 "$uvm_dir/rp_env_pkg.sv" "$uvm_dir/rp_scenarios_pkg.sv"
                 "$uvm_dir/rp_advanced_top.sv")
        ;;
    *)
        echo "Unsupported UVM target: $RP_UVM_TARGET" >&2
        exit 2
        ;;
esac

printf 'Building %s with %s\n' "$top" "$("$verilator" --version)"
if ! "$verilator" --binary --timing --assert \
    -Wno-fatal -j "${UVM_JOBS:-2}" --output-groups 8 -CFLAGS -O0 \
    --timescale 1ns/1ps \
    --top-module "$top" --Mdir "$build_dir/obj" \
    +define+UVM_NO_DPI "+incdir+$uvm_home/src" \
    "${flags[@]}" "$uvm_home/src/uvm_pkg.sv" "${rtl_sources[@]}" \
    "${sources[@]}" > "$build_dir/build.log" 2>&1; then
    tail -n 40 "$build_dir/build.log" >&2
    exit 1
fi

if [[ ${RP_UVM_BUILD_ONLY:-0} == 1 ]]; then exit 0; fi
ulimit -c 0
"$build_dir/obj/V$top" "$@" | tee "$build_dir/simulation.log"
