#!/usr/bin/env bats
# Run: mise x bats@1.11.1 -- bats test/env/functions/envs.bats

setup() {
  FUNCTIONS="$BATS_TEST_DIRNAME/../../../env/functions"
}

# usage: run_envs [VAR=value ...] -- [envs args]
run_envs() {
  local -a vars=()
  while [[ $# -gt 0 && $1 != -- ]]; do
    vars+=("$1")
    shift
  done
  shift
  run env -i PATH="$PATH" HOME="$HOME" "${vars[@]}" \
    zsh -f -c 'fpath=("$1" $fpath); autoload -Uz envs; envs "${@:2}"' _ "$FUNCTIONS" "$@"
}

rep() {
  printf "$1%.0s" $(seq 1 "$2")
}

@test 'name-based masking' {
  run_envs MY_SECRET=hunter2 DB_PASSWORD=x GREETING=hello --
  [[ $status == 0 ]]
  [[ $output == *'MY_SECRET=********'* ]]
  [[ $output == *'DB_PASSWORD=********'* ]]
  [[ $output == *'GREETING=hello'* ]]
  [[ $output != *hunter2* ]]
}

@test 'name rule is case-insensitive' {
  run_envs my_Token=abc123 --
  [[ $output == *'my_Token=********'* ]]
}

@test 'value prefixes are masked under innocent names' {
  local -a vals=(
    "gh""p_$(rep a 36)"
    "gh""o_$(rep b 36)"
    "gh""s_$(rep c 36)"
    "github""_pat_$(rep d 30)"
    "gl""pat-$(rep e 20)"
    "xo""xb-$(rep 1 12)-abc"
    "xo""xp-$(rep 2 12)-abc"
    "AK""IA$(rep A 16)"
    "AS""IA$(rep B 16)"
    "s""k-$(rep f 24)"
    "ey""J$(rep a 10).$(rep b 10).$(rep c 10)"
  )
  local v
  for v in "${vals[@]}"; do
    run_envs "HARMLESS=$v" -- harmless
    [[ $status == 0 ]]
    [[ $output == 'HARMLESS=********' ]]
  done
}

@test 'plain value containing sk- inside a word is kept' {
  run_envs HARMLESS=disk-usage --
  [[ $output == *'HARMLESS=disk-usage'* ]]
}

@test 'allowlisted names skip the name rule' {
  run_envs SSH_AUTH_SOCK=/tmp/agent.sock KEYTIMEOUT=1 --
  [[ $output == *'SSH_AUTH_SOCK=/tmp/agent.sock'* ]]
  [[ $output == *'KEYTIMEOUT=1'* ]]
}

@test 'allowlisted name with a token value is still masked' {
  local tok="gh""p_$(rep a 36)"
  run_envs "SSH_AUTH_SOCK=$tok" --
  [[ $output == *'SSH_AUTH_SOCK=********'* ]]
}

@test 'path suffix with a path value is not masked' {
  run_envs SECRET_FILE=/etc/secret.txt 'TOKEN_PATH=~/tok' KEY_DIR=./keys --
  [[ $output == *'SECRET_FILE=/etc/secret.txt'* ]]
  [[ $output == *'TOKEN_PATH=~/tok'* ]]
  [[ $output == *'KEY_DIR=./keys'* ]]
}

@test 'path suffix with a non-path value is masked' {
  run_envs SECRET_FILE=notapath --
  [[ $output == *'SECRET_FILE=********'* ]]
}

@test 'token value under a _PATH name is still masked' {
  local tok="gh""p_$(rep a 36)"
  run_envs "TOKEN_PATH=/x/$tok" "OTHER_PATH=$tok" --
  [[ $output == *'OTHER_PATH=********'* ]]
  [[ $output == *'TOKEN_PATH=********'* ]]
}

@test 'credential url is partially masked' {
  run_envs "REPO=https://user:pw""d@example.com/a/b" "REPO2=ssh://git@example.com:22/x" --
  [[ $output == *'REPO=https://****@example.com/a/b'* ]]
  [[ $output == *'REPO2=ssh://****@example.com:22/x'* ]]
  [[ $output != *pwd* ]]
}

@test 'url without credentials is untouched' {
  run_envs REPO=https://example.com/a@b --
  [[ $output == *'REPO=https://example.com/a@b'* ]]
}

@test 'unexported variable is not listed' {
  run env -i PATH="$PATH" HOME="$HOME" FOO=bar \
    zsh -f -c 'fpath=("$1" $fpath); autoload -Uz envs; hidden_var=1; envs' _ "$FUNCTIONS"
  [[ $output == *'FOO=bar'* ]]
  [[ $output != *hidden_var* ]]
}

@test 'filter is a case-insensitive substring' {
  run_envs AWS_REGION=eu AWS_OTHER=x FOO=bar -- aws
  [[ $status == 0 ]]
  [[ $output == *'AWS_REGION=eu'* ]]
  [[ $output == *'AWS_OTHER=x'* ]]
  [[ $output != *FOO* ]]
  run_envs AWS_REGION=eu FOO=bar -- AwS_re
  [[ $output == 'AWS_REGION=eu' ]]
}

@test 'exit 1 and no output when nothing matches' {
  run_envs FOO=bar -- zzz_no_such_name
  [[ $status == 1 ]]
  [[ -z $output ]]
}

@test '-h prints usage and exits 0' {
  run_envs -- -h
  [[ $status == 0 ]]
  [[ $output == *'Usage: envs'* ]]
  run_envs -- --help
  [[ $status == 0 ]]
  [[ $output == *'Usage: envs'* ]]
}

@test 'multi-line value shows as backslash n' {
  run_envs "MULTI=$(printf 'one\ntwo')" -- multi
  [[ $output == 'MULTI=one\ntwo' ]]
}

@test 'long value is cut to 200 characters with an ellipsis' {
  local long
  long=$(rep x 250)
  run_envs "LONGVAR=$long" -- longvar
  [[ $output == "LONGVAR=$(rep x 200)…" ]]
}

@test 'long secret is exactly the mask' {
  local long
  long=$(rep x 400)
  run_envs "MY_SECRET=$long" -- my_secret
  [[ $output == 'MY_SECRET=********' ]]
  run_envs "LONGTOK=gh""p_$(rep a 400)" -- longtok
  [[ $output == 'LONGTOK=********' ]]
}

@test 'output is sorted by name' {
  run_envs ZED=1 ALPHA=1 MID=1 -- ''
  local list
  list=$(printf '%s\n' "$output" | cut -d= -f1)
  [[ $list == "$(printf '%s\n' "$list" | LC_ALL=C sort)" ]]
}

@test '-n lists names only' {
  run_envs MY_SECRET=hunter2 GREETING=hello -- -n
  [[ $status == 0 ]]
  [[ $output == *GREETING* ]]
  [[ $output == *MY_SECRET* ]]
  [[ $output != *=* ]]
  [[ $output != *hunter2* ]]
}

@test '-n with a filter works in both orders, case-insensitively' {
  run_envs AWS_REGION=eu FOO=bar -- -n AwS
  [[ $status == 0 ]]
  [[ $output == 'AWS_REGION' ]]
  run_envs AWS_REGION=eu FOO=bar -- aws --names
  [[ $status == 0 ]]
  [[ $output == 'AWS_REGION' ]]
}

@test '-n with no match exits 1 with empty output' {
  run_envs FOO=bar -- -n zzz_no_such_name
  [[ $status == 1 ]]
  [[ -z $output ]]
}

@test 'unknown option exits 2' {
  run_envs FOO=bar -- --bogus
  [[ $status == 2 ]]
}

@test 'exported variables named like internal locals keep their own value' {
  run env -i PATH="$PATH" HOME="$HOME" mask=visible allowlist=listed \
    zsh -f -c 'fpath=("$1" $fpath); autoload -Uz envs; envs' _ "$FUNCTIONS"
  [[ $output == *'mask=visible'* ]]
  [[ $output == *'allowlist=listed'* ]]
}

@test 'envs leaves match and helper functions untouched in the caller' {
  run env -i PATH="$PATH" HOME="$HOME" FOO=bar \
    zsh -f -c 'fpath=("$1" $fpath); autoload -Uz envs; match=(keep); envs >/dev/null; print -r -- $match; whence -w usage __envs_usage' _ "$FUNCTIONS"
  [[ ${lines[0]} == keep ]]
  [[ $output != *function* ]]
}

@test 'PAT is masked only as a whole name part' {
  run_envs PAT=x GITHUB_PAT=x GL_PAT_RO=x --
  [[ $output == *'PAT=********'* ]]
  [[ $output == *'GITHUB_PAT=********'* ]]
  [[ $output == *'GL_PAT_RO=********'* ]]
  run_envs MANPATH=/usr/share/man FPATH=/x COMPAT_MODE=on PATTERN=abc --
  [[ $output == *'MANPATH=/usr/share/man'* ]]
  [[ $output == *'FPATH='*':/x'* ]]
  [[ $output == *'COMPAT_MODE=on'* ]]
  [[ $output == *'PATTERN=abc'* ]]
  [[ $output == *"PATH=${PATH:0:20}"* ]]
}
