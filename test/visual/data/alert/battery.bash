# synthetic: normal/battery.bash with 5% and discharging
sample_vars=(g_battery_info)
declare -A g_battery_info=(
    ['capacity']='5'
    ['missing']='0'
    ['status']='Discharging'
)
