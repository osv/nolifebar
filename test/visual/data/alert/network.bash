# synthetic: normal/network.bash with heavy traffic, slow ping and weak Wi-Fi
sample_vars=(g_network_metric_values g_network_metric_formatted g_network_metric_alerts g_network_rx_history_values g_network_tx_history_values g_network_rx_history_60 g_network_tx_history_60)
declare -A g_network_metric_values=(
    ['ping']='950'
    ['rx']='9500'
    ['rx_60']='2100'
    ['torrent_running']='--'
    ['tx']='2500'
    ['tx_60']='820'
    ['wifi_active_interface']='wlp0s20f3'
    ['wifi_signal_level']='88'
    ['wifi_ssid']='TestNet'
    ['wifi_status']='On'
)
declare -A g_network_metric_formatted=(
    ['ping']='Ping 950'
    ['rx']='↓  9500KB'
    ['rx_60']='D60  2100KB'
    ['torrent_running']='Torrnt --'
    ['tx']='↑  2500KB'
    ['tx_60']='U60   820KB'
    ['wifi_active_interface']='Iw wlp0s20f3'
    ['wifi_signal_level']='Lvl -88db'
    ['wifi_ssid']='ID TestNet'
    ['wifi_status']='Wifi On'
)
declare -A g_network_metric_alerts=(
    ['ping']='ON'
    ['rx']='ON'
    ['rx_60']='ON'
    ['tx']='ON'
    ['tx_60']='ON'
    ['wifi_signal_level']='ON'
)
g_network_rx_history_values=( '900' '150' '9500' '20' '150' '900' '150' '20' '20' '3' '9500' '3' '4000' '9500' '3' '0' '900' '20' '900' '150' '20' '4000' '150' '20' '900' '0' '0' '900' '150' '3' '9500' '20' '3' '150' '150' '0' '4000' '0' '9500' '900' )
g_network_tx_history_values=( '400' '10' '10' '2500' '10' '400' '60' '400' '60' '0' '0' '10' '60' '2500' '2500' '0' '0' '2500' '2500' '10' '2500' '400' '2500' '60' '10' '2500' '60' '2500' '10' '0' '60' '10' '2' '400' '0' '60' '0' '2' '10' '2' )
g_network_rx_history_60=( '1' '2' '0' '0' '0' '0' '1' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '0' '0' '0' '12' )
g_network_tx_history_60=( '8' '5' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '0' '0' '0' '0' '0' '0' '0' '3' '0' '1' '0' '0' '12' )
