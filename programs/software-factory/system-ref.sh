# shellcheck shell=bash
# Which system a commit deploys. Shared by factory-deploy, which builds it, and
# factory-ctl wait-deploy, which compares it with the running one.

# system_ref <owner/repo> <sha> <host>: the flake reference of that host's system.
system_ref() { echo "github:$1/$2#nixosConfigurations.$3.config.system.build.toplevel"; }
