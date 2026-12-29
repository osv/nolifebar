#!/usr/bin/env bash
source "${BASH_SOURCE[0]%/*}/testlib.bash"

# Every receive validates one complete real dzen2 frame and its click bindings.
receive() {
    read_line output
    frame=$line
    # The memory bar comes before the clickable flags.
    [[ $frame == '^p('*"$click_prefix"* && $frame == *$'^ca()^ca()\n' ]]
    local newlines=${frame//[^$'\n']/}
    assert_eq "${#newlines}" 1
    expect_quiet output 5
}
sample() { input "$1"$'\n'; receive; }
metrics() { local metric; for metric in "$@"; do assert_has "$frame" "^ba(57,_LEFT)$metric"; done; }

test_nvidia_default_renderer_before_and_after_sample() {
    export CFG_BACKEND=plain MOD_NAME=MOD_NVIDIA
    stub nvidia-smi <<< 'exec cat'
    start_shell <<'SCRIPT'
exec bash "$MODULE_CORE_DIR/mod_nvidia"
SCRIPT
    expect_line output $'GPU  --%  --°\n'
    input $'0, GPU, 11, 24.15, 8192, 4096, 4096, 42, 55, 0, 0, 1500, 900\n'
    expect_line output $'GPU  42%  55°\n'
}

test_nvidia_csv_to_real_dzen2_renderer_through_worker_and_broker() {
    export LC_ALL=C.utf8 LANGUAGE=uk:ru CFG_BACKEND=dzen2 CFG_HEIGHT=24 MOD_NAME=MOD_NVIDIA
    cat > "$RESOURCE_FILE" <<'CONFIG'
CFG_DEFAULT_DRAW_FLAG_PARAMS=()
MOD_NVIDIA_init_vars() {
    c_gpu_index=3
    c_interval=7
    # Expose the two parsed fields absent from the default long view as well.
    c_visible_metrics_long+=(name memory.total)
}
CONFIG
    stub nvidia-smi <<'SCRIPT'
[[ $LC_ALL == C ]] || exit 16
[[ $# == 6 && $1 == -i && $2 == 3 && $3 == -l && $4 == 7 ]] || exit 13
[[ $5 == --query-gpu=index,name,fan.speed,power.draw,memory.total,memory.free,memory.used,utilization.gpu,temperature.gpu,utilization.decoder,utilization.encoder,clocks.current.graphics,clocks.current.memory ]] || exit 14
[[ $6 == --format=csv,noheader,nounits ]] || exit 15
printf '%s\n' "$BASHPID" > "$TMP_DIR/nvidia-source-pid"
exec cat
SCRIPT
    start_shell <<'SCRIPT'
exec bash "$MODULE_CORE_DIR/mod_nvidia"
SCRIPT
    local click_prefix="^ca(1, kill -SIGUSR1 $pid)^ca(3, kill -SIGUSR2 $pid)" frame first second source_pid worker
    receive # Initial placeholder, before any hardware data.
    await test -s "$TMP_DIR/nvidia-source-pid"
    source_pid=$(<"$TMP_DIR/nvidia-source-pid")
    children; local -a before=("${child_pids[@]}")
    assert_eq "$(readlink -f "/proc/$pid/exe")" "$(readlink -f "$BROKER")"
    assert_eq "${#before[@]}" 2
    assert_has " ${before[*]} " " $source_pid "
    for worker in "${before[@]}"; do
        [[ $worker == "$source_pid" ]] || assert_file "/proc/$worker/comm" $'bash\n'
    done
    sample '3, NVIDIA Тест\GPU, 11, 24.15, 8192, 6000, 2192, 71, 69, 2, 0, 1500, 900'
    first=$frame
    metrics 'Pwr  24W' 'GPU  71%' 'Dec   2%' 'Enc   0%'
    assert_lacks "$frame" '24.15'; assert_lacks "$frame" 'Fre '
    assert_has "$frame" '^ro(60x11)^p(-57;0)^ba(57,_LEFT)Pwr  24W'
    assert_has "$frame" '^r(60x10-0+10)^fg(<WIDGET_FLAG_BG>)^p(-57;0)^ba(57,_LEFT)GPU  71%'
    signal USR1; receive
    metrics 'Fre 6000M' 'Use 2192M' 'Fan  11%' 't    69°C' 'Pwr  24W' 'GPU  71%' 'M  900MHz' 'P 1500MHz' 'Dec   2%' 'Enc   0%' 'NVIDIA Тест\GPU' 'Ttl 8192M'
    signal USR1; receive; assert_eq "$frame" "$first"
    sample '3, NVIDIA Другий, 0, 31.99, 16384, 1024, 15360, 10, 80, 0, 3, 900, 1500'
    metrics 'Pwr  31W' 'GPU  10%' 'Dec   0%' 'Enc   3%'
    assert_lacks "$frame" 'Pwr  24W'
    assert_has "$frame" '^r(60x11)^fg(<WIDGET_FLAG_BG>)^p(-57;0)^ba(57,_LEFT)Pwr  31W'
    assert_has "$frame" '^ro(60x10-0+10)^p(-57;0)^ba(57,_LEFT)GPU  10%'
    signal USR1; receive
    metrics 'Fre 1024M' 'Use 15360M' 'Fan   0%' 't    80°C' 'Pwr  31W' 'GPU  10%' 'M 1500MHz' 'P  900MHz' 'Dec   0%' 'Enc   3%' 'NVIDIA Другий' 'Ttl 16384M'
    children; assert_eq "${child_pids[*]}" "${before[*]}"
    close_channel "$proc.in"; expect_exit 1
    drain "$proc.out"; assert_eq "$reply" ''
    drain "$proc.err"; assert_has "$reply" 'no restart'
    assert_children_gone "${before[@]}"
}

# The shipped config draws a memory bar; it must survive the frame rendered
# before nvidia-smi answers, and unsupported "[N/A]" memory values.
test_nvidia_shipped_config_renders_without_memory_values() {
    export CFG_BACKEND=dzen2 MOD_NAME=MOD_NVIDIA RESOURCE_FILE=$CORE/cfg-top-bar.rc
    stub nvidia-smi <<< 'exec cat'
    start_shell <<'SCRIPT'
exec bash "$MODULE_CORE_DIR/mod_nvidia"
SCRIPT
    local filled='^fg(<BAR1>)^r(' line
    read_line output; assert_has "$line" "^ca(1, kill -SIGUSR1 $pid)"; assert_lacks "$line" "$filled"
    input $'0, GPU, 11, 24.15, [N/A], [N/A], [N/A], 71, 69, 2, 0, 1500, 900\n'
    read_line output; assert_has "$line" 'Pwr  24W'; assert_lacks "$line" "$filled"
    input $'0, GPU, 11, 25.15, 8192, 4096, 4096, 71, 69, 2, 0, 1500, 900\n'
    read_line output; assert_has "$line" 'Pwr  25W'; assert_has "$line" "$filled"
    alive
}

test_nvidia_unavailable_values_are_dashes() {
    export CFG_BACKEND=plain MOD_NAME=MOD_NVIDIA
    stub nvidia-smi <<< 'exit 0'
    run_module nvidia <<'SCRIPT'
mod_init_vars
mod_on_data '0, GPU, [N/A], [N/A], [N/A], [Not Supported], 4096, 42, [Unknown Error], [N/A], 0, [N/A], 900'
for key in fan.speed power.draw memory.total memory.free temperature.gpu utilization.decoder clocks.current.graphics utilization.gpu; do
    printf '%s|' "${g_nvidia_metric_formatted[$key]}"
done
printf '\n%s\n' "${g_nvidia_metric_alerts[power.draw]}"
mod_draw_default
c_gpu_metrics_fmt[power.draw]='Pwr %4.1fW'
mod_on_data '0, GPU, 1, [N/A], 1, 1, 1, 1, 1, 1, 1, 1, 1'
printf '%s\n' "${g_nvidia_metric_formatted[power.draw]}"
c_gpu_metrics_fmt[power.draw]='%% Pwr %% %3iW'
mod_on_data '0, GPU, 1, [N/A], 1, 1, 1, 1, 1, 1, 1, 1, 1'
printf '%s\n' "${g_nvidia_metric_formatted[power.draw]}"
SCRIPT
    assert_eq "$output" $'Fan  --%|Pwr  --W|Ttl   --M|Fre   --M|t    --°C|Dec  --%|P   --MHz|GPU  42%|\nOFF\nGPU  42%  --°\nPwr   --W\n% Pwr %  --W\n'
    assert_lacks "$diagnostics" 'printf'
}

test_nvidia_additional_render_params_old_and_new_name() {
    export CFG_BACKEND=dzen2 CFG_HEIGHT=24 MOD_NAME=MOD_NVIDIA
    stub nvidia-smi <<< 'exit 0'
    run_module nvidia <<'SCRIPT'
mod_init_vars
com_dzen2_draw_flags() { shift 4; printf '%s\n' "$*"; }
g_nvidia_dzen2_show_short_metric=1
additional_render_params=(-label OLD)
c_additional_render_params=(-label NEW)
nvidia_draw_flags out
SCRIPT
    assert_has "$output" '-flag_x_padding 3 -label OLD -label NEW'
}

run_tests
