# carTerm local shell integration (zsh). Part of carTerm, Apache License 2.0.
# libghostty starts a local zsh with ZDOTDIR pointing here (shell-integration = detect,
# GHOSTTY_RESOURCES_DIR = carTerm's bundle); see technical-design.md §4.4.
#
# Put ZDOTDIR back the way it was, so zsh reads the user's own .zprofile/.zshrc/.zlogin
# next, and load the user's .zshenv as zsh would have.
if [[ -n "${GHOSTTY_ZSH_ZDOTDIR+X}" ]]; then
    'builtin' 'export' ZDOTDIR="$GHOSTTY_ZSH_ZDOTDIR"
    'builtin' 'unset' 'GHOSTTY_ZSH_ZDOTDIR'
else
    'builtin' 'unset' 'ZDOTDIR'
fi

{
    'builtin' 'typeset' __carterm_zshenv="${ZDOTDIR-$HOME}/.zshenv"
    [[ ! -r "$__carterm_zshenv" ]] || 'builtin' 'source' '--' "$__carterm_zshenv"
} always {
    if [[ -o 'interactive' ]]; then
        # ${(%):-%x} is this file; the prompt marks live next to it.
        'builtin' 'source' '--' "${${(%):-%x}:A:h}/carterm-integration"
    fi
    'builtin' 'unset' '__carterm_zshenv'
}
