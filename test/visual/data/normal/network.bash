sample_vars=(g_network_metric_values g_network_metric_formatted g_network_metric_alerts g_network_rx_history_values g_network_tx_history_values g_network_rx_history_60 g_network_tx_history_60)
declare -A g_network_metric_values=(
    ['ping']='48'
    ['rx']='12'
    ['rx_60']='0'
    ['torrent_running']='--'
    ['tx']='12'
    ['tx_60']='1'
    ['wifi_active_interface']='wlp0s20f3'
    ['wifi_signal_level']='32'
    ['wifi_ssid']='TestNet'
    ['wifi_status']='On'
)
declare -A g_network_metric_formatted=(
    ['ping']='Ping  48'
    ['rx']='↓    12KB'
    ['rx_60']='D60     0KB'
    ['torrent_running']='Torrnt --'
    ['tx']='↑    12KB'
    ['tx_60']='U60     1KB'
    ['wifi_active_interface']='Iw wlp0s20f3'
    ['wifi_signal_level']='Lvl -32db'
    ['wifi_ssid']='ID TestNet'
    ['wifi_status']='Wifi On'
)
declare -A g_network_metric_alerts=(
    ['ping']='OFF'
    ['rx']='OFF'
    ['rx_60']='OFF'
    ['tx']='OFF'
    ['tx_60']='OFF'
    ['wifi_signal_level']='OFF'
)
g_network_rx_history_values=( '1' '0' '1184' '1' '0' '1256' '0' '0' '1330' '0' '1' '2' '0' '0' '0' '0' '1' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '0' '0' '0' '12' )
g_network_tx_history_values=( '2' '0' '24' '10' '0' '26' '0' '0' '26' '0' '8' '5' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '1' '0' '0' '12' )
g_network_rx_history_60=( '1' '2' '0' '0' '0' '0' '1' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '0' '0' '0' '12' )
g_network_tx_history_60=( '8' '5' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '1' '0' '0' '12' )
