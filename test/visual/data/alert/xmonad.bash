# synthetic: normal/xmonad.bash with a floating window, hidden windows and a key prefix
sample_vars=(g_xmonad_state)
declare -A g_xmonad_state=(
    ['float']='1'
    ['hidden']='3'
    ['key_hints']=''
    ['key_prefix']='M-x'
    ['layout']='tall'
    ['position']='1/2'
)
