sample_vars=(g_disk_io_metric_values g_disk_io_metric_formatted g_disk_io_metric_alerts g_disk_io_rx_history_values g_disk_io_tx_history_values)
declare -A g_disk_io_metric_values=(
    ['iops_read']='11'
    ['iops_write']='0'
    ['read']='126'
    ['write']='0'
)
declare -A g_disk_io_metric_formatted=(
    ['iops_read']='I    11/s'
    ['iops_write']='O     0/s'
    ['read']='R    126K'
    ['write']='W      0K'
)
declare -A g_disk_io_metric_alerts=(
    ['iops_read']='OFF'
    ['iops_write']='OFF'
    ['read']='OFF'
    ['write']='OFF'
)
g_disk_io_rx_history_values=( '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '18' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '126' )
g_disk_io_tx_history_values=( '2232' '20' '2662' '0' '156' '1200' '0' '0' '2084' '0' '2386' '0' '0' '776' '0' '776' '8' '2398' '0' '0' '820' '0' '700' '0' '0' '1128' '192' '662' '102' '68' '1056' '0' '1038' '0' '0' '654' '0' '0' '670' '0' )
