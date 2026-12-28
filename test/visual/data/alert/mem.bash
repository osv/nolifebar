# synthetic: normal/mem.bash with 90% swap and little free memory
sample_vars=(g_mem_stats)
declare -A g_mem_stats=(
    ['mem_available']='2015656'
    ['mem_buffers']='           1848'
    ['mem_cached']='2624308'
    ['mem_cached_raw']='         4699700'
    ['mem_free']='       17314792'
    ['mem_shared']='          1955416'
    ['mem_sreclaimable']='   6880024'
    ['mem_swap_cache']='           0'
    ['mem_swap_free']='3276236'
    ['mem_swap_total']='     32762364'
    ['mem_total']='      65525756'
    ['mem_used']='38584808'
    ['mem_used_effective']='62241802'
    ['mem_used_other']='36038707'
    ['mem_used_swap']='29486128'
    ['mem_used_without_arc']='13424123'
    ['used_percentage']='95'
    ['zfs_arc_c_min']='2047679'
    ['zfs_arc_size']='25160685'
)
