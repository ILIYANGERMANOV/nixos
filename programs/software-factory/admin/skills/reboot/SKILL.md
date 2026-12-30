---
name: reboot
description: Reboot the software factory server. Every live agent ends. The servers of admin, chief and every enabled repository come back on their own, agents in tmux do not. Use only when the person asks to reboot, or agrees to it after a kernel update or a wedged system.
---

# Reboot

1. Run `factory-ctl status` and tell the person two numbers:
   - `Live agents: N`: all of them end, this session included.
   - `terminate would not end M:`: these M do not come back on their own.
     They are the agents in tmux, and the sessions of admin and chief. No such
     line: 0.
   - `unknown`: say that the number of agents is unknown, never 0.
2. Say that the servers come back, and that `/chief resume <run>` picks up a chief
   run. Ask for a clear yes.
3. Run `factory-ctl reboot`. It is refused within 10 minutes of the last boot.
4. Tell the person this session ends with the reboot and the admin server is
   back in about a minute.
