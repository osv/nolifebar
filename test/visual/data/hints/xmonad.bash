# synthetic: normal/xmonad.bash with a pressed prefix and the hints for its keys
sleep 3 # xmonad publishes hints long after the start, so the bar must be the first window
sample_vars=(g_xmonad_state)
declare -A g_xmonad_state=(
    ['float']=''
    ['hidden']=''
    ['key_hints']=$'t\tToggle scratchpad terminal\nm\tToggle scratchpad mocp\nc\tToggle scratchpad calculator\na\ttall\nd\tmasterTabs'
    ['key_prefix']='M-s'
    ['layout']='floats'
    ['position']='1/2'
)
