# shellcheck shell=bash
main() {
  local cmd="${1:-help}"
  shift || true
  case "$cmd" in
    start) cmd_start "$@" ;;
    stop) cmd_stop "$@" ;;
    restart) cmd_restart "$@" ;;
    restart-all) cmd_restart_all ;;
    account) cmd_account "$@" ;;
    account-swap) cmd_account_swap "$@" ;; # the job of a switch, never run by hand
    resolve) cmd_resolve "$@" ;;
    terminate) cmd_terminate "$@" ;;
    status) cmd_status ;;
    stats) cmd_stats ;;
    mem) cmd_mem ;;
    kill) cmd_kill "$@" ;;
    free-disk) cmd_free_disk "$@" ;;
    root-shells) cmd_root_shells ;;
    deploy) cmd_deploy ;;
    wait-deploy) cmd_wait_deploy "$@" ;;
    rollback | reboot | poweroff | gc) cmd_root_op "$cmd" ;;
    boot) cmd_boot "$@" ;;
    help | --help | -h) usage ;;
    *)
      usage >&2
      exit 1
      ;;
  esac
}

usage() {
  cat <<'EOF'
factory-ctl - run the software factory

  start <name|git-url> [name]   clone if needed, start, and start at boot
  stop [--force] <name>         stop, and do not start at boot
  restart [--force] <name>      restart a running server
  restart-all                   restart every server, admin and chief included;
                                ends all their sessions without asking
  account list                  the Claude accounts, and which one is active
  account switch [text]         move to the account whose email or organization
                                holds the text, or to the only other one;
                                ends all sessions without asking
  account new                   put the current login away, to log in to another
                                account; ends all sessions without asking
  resolve <name>                SSH URLs of the bot's repositories named <name>
  terminate [--force] [name]    end Remote Control sessions; servers keep running
  status                        servers, live agents, local work, last deploy
  stats                         RAM, disk, CPU, temps, fan, battery; health
  mem                           the biggest cgroups and processes by memory
  kill [--force] <pid>          end a process of this user, TERM then KILL
  kill ghcid <worktree>|--all   stop the GHCi daemons of a worktree, or all
  free-disk plan|apply          list or delete what can be reclaimed
  root-shells                   keep main's dev shells and flake inputs from GC
  deploy                        deploy main's tip once CI is green
  wait-deploy <sha>             wait until this box runs that commit
  rollback | reboot | poweroff | gc
                                root operations, run by fixed units

Exit codes: 2 = refused; 3 = not cloned, needs a URL.
EOF
}

main "$@"
