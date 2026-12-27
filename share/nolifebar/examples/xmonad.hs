-- Minimal xmonad config for the nolifebar "xmonad" module (mod_xmonad).
--
-- Try it: copy to ~/.config/xmonad/xmonad.hs (or ~/.xmonad/xmonad.hs) and run
-- "xmonad --recompile". Needs xmonad-contrib 0.17 or newer, and xmonadctl for
-- clicks on the layout icon. To extend your own config, take the parts marked
-- (1), (2) and (3).

import qualified Data.Map as M
import qualified Data.Set as S

import XMonad
import XMonad.Actions.CycleSelectedLayouts (cycleThroughLayouts)
import XMonad.Actions.Submap (submap)
import XMonad.Hooks.ManageDocks (avoidStruts, docks)
import XMonad.Hooks.ServerMode (serverModeEventHookCmd')
import XMonad.Hooks.StatusBar (xmonadPropLog')
import XMonad.Layout.Grid (Grid (..))
import XMonad.Layout.Renamed (Rename (Replace), renamed)
import qualified XMonad.StackSet as W
import XMonad.Util.EZConfig (additionalKeys)

main :: IO ()
main = xmonad $ docks $ def
  { modMask         = mod4Mask
  , layoutHook      = avoidStruts myLayouts
  , logHook         = statusLogHook
  , startupHook     = setProp "KEY_PREFIX" ""
  , handleEventHook = serverModeEventHookCmd' (return myCommands)
  } `additionalKeys`
  [ ((mod4Mask, xK_x), withKeyPrefix "M-x" $ submap $ M.fromList
      [ ((0, xK_t), spawn "xterm")
      , ((0, xK_g), sendMessage (JumpToLayout "grid"))
      ])
  ]

-- Layout names select the icons, see c_layout_icons in mod_xmonad.
myLayouts = named "tall" (Tall 1 (3/100) (1/2)) ||| named "monocle" Full ||| named "grid" Grid
  where named name = renamed [Replace name]

-- Same names, same order: used to cycle backwards.
myLayoutNames :: [String]
myLayoutNames = ["tall", "monocle", "grid"]

-- (1) Publish the state as _XMONAD_LOG_* root window properties.
--     An empty string means "nothing to show".
setProp :: String -> String -> X ()
setProp name = xmonadPropLog' ("_XMONAD_LOG_" ++ name)

statusLogHook :: X ()
statusLogHook = do
  ws <- gets windowset
  visible <- gets mapped
  let workspace  = W.workspace (W.current ws)
      hidden     = length $ filter (`S.notMember` visible) (W.index ws)
      position s = show (length (W.up s) + 1) ++ "/" ++ show (length (W.integrate s))
      isFloat    = maybe False (`M.member` W.floating ws) (W.peek ws)
  setProp "LAYOUT"   $ description (W.layout workspace)
  setProp "POSITION" $ maybe "" position (W.stack workspace)
  setProp "HIDDEN"   $ if hidden > 0 then show hidden else ""
  setProp "FLOAT"    $ if isFloat then "1" else ""

-- (2) The log hook does not run while a submap waits for a key, so the key
--     binding publishes its prefix itself.
withKeyPrefix :: String -> X () -> X ()
withKeyPrefix prefix action = setProp "KEY_PREFIX" prefix >> action >> setProp "KEY_PREFIX" ""

-- (3) Commands for xmonadctl, sent by clicks on the layout icon.
myCommands :: [(String, X ())]
myCommands =
  [ ("next-layout",    sendMessage NextLayout)
  , ("prev-layout",    cycleThroughLayouts (reverse myLayoutNames))
  , ("default-layout", asks (layoutHook . config) >>= setLayout)
  ]
