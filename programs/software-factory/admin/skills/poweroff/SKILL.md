---
name: poweroff
description: Power off the software factory server. Every live agent ends and nothing comes back until someone powers the box on by hand. Use only when the person asks to power off or shut down the server.
---

# Power off

1. Run `factory-ctl status` and tell the person two numbers:
   - `Live agents: N`: all of them end, this session included.
   - `terminate would not end M:`: these M do not come back on their own,
     even once the box is on again. They are the agents in tmux, and the sessions
     of admin and chief. No such line: 0.
   - `unknown`: say that the number of agents is unknown, never 0.
2. Warn them the box stays off until someone powers it on:
   - Lenovo: press the power button, or unplug and replug AC.
   - Hetzner: power it on from the Hetzner Cloud console.
3. Tell them this session ends with the poweroff, and ask for a clear yes.
   Anything else: change nothing.
4. Run `factory-ctl poweroff` and stop: it returns at once and the session
   may die before any later message reaches the phone.
