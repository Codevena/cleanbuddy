# VHS tape — records demo/cleanbuddy.gif
# Render with:  vhs demo/cleanbuddy.tape   (run from the repo root)
# Drives the REAL tool against a safe /tmp fixture (never touches ~/Developer).

Output demo/cleanbuddy.gif

Require cleanbuddy
Require gum

Set Shell "bash"
Set FontSize 16
Set Width 1100
Set Height 760
Set Padding 22
Set Theme "Catppuccin Mocha"
Set TypingSpeed 60ms

# --- hidden setup: build the fixture + scope cleanbuddy to it ---
Hide
Type "bash demo/fixture.sh >/dev/null 2>&1" Enter
Type "export XDG_CONFIG_HOME=/tmp/cleanbuddy-demo-cfg" Enter
Type "clear" Enter
Show

# --- launch ---
Type "cleanbuddy" Sleep 400ms Enter
Sleep 2.5s

# --- Scan only (3rd menu item): show the colored table + disk gauge ---
Down Sleep 400ms
Down Sleep 400ms
Enter
Sleep 3.5s
Enter          # "Press Enter to return to the menu"
Sleep 1.5s

# --- Spring Clean (1st item): preview -> confirm -> live progress -> summary ---
Enter
Sleep 2.8s     # spinner + preview + estimate
Enter          # gum confirm "Start cleaning?" -> Yes
Sleep 3.2s     # live per-item delete progress + summary card
Enter          # back to menu
Sleep 1.5s

# --- Scan again: prove the active projects survived (only protected node_modules left) ---
Down Sleep 300ms
Down Sleep 300ms
Enter
Sleep 3.2s
Enter
Sleep 1.2s

# --- Quit (last item) ---
Down Sleep 250ms
Down Sleep 250ms
Down Sleep 250ms
Down Sleep 250ms
Down Sleep 250ms
Down Sleep 250ms
Enter
Sleep 1.8s

# --- hidden teardown ---
Hide
Type "rm -rf /tmp/cleanbuddy-demo /tmp/cleanbuddy-demo-cfg" Enter
