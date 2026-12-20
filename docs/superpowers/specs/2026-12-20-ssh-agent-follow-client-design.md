# Make tranquility's forwarded SSH agent follow the client in use

## Why

Ian works on tranquility through `herdr --remote`, from a Mac and from a Windows
PC (WSL2). Keys stay in 1Password on those clients and reach tranquility through
agent forwarding. After moving from one client to the other, ssh on tranquility
kept asking the first one for signatures.

Two causes:

- herdr keeps `herdr.sock.agent` on the first client for as long as that client
  is attached, even after a second one attaches.
- The "latest login wins" code ran only from `.zshrc`, which `herdr --remote`
  never reads, and every new pane repointed `~/.ssh/agent-forwarded.sock` at the
  socket it inherited, which is herdr's.

## Behaviour

- A new SSH login that carries an agent takes over, interactive or not.
- Nothing but a login or the manual command moves a live link. A pane, popup or
  nested shell that inherited a socket never does.
- When the linked client disconnects, the newest one still answering takes over.
- `ssh-agent-here` moves the link to the machine it is typed on. It needs no
  argument: the Enter keypress makes that client's SSH connection the one that
  most recently received data. If that isn't clear-cut it changes nothing and
  asks for a retry or an address.

## Approaches

1. **Newest login wins, plus a manual command (chosen).** Predictable, and keys
   stay off tranquility. Walking back to a client that never detached needs a
   reattach or `ssh-agent-here`.
2. **A dedicated key on tranquility's disk.** Independent of the client, but the
   disk doesn't appear to be encrypted. The fallback if 1 proves unreliable.
3. **Follow traffic continuously.** herdr doesn't expose the active client, and
   background keepalives make passive guessing fragile. Rejected.

## Limits

- 1Password must be running and unlocked on the client.
- Relies on sshd's `/tmp/ssh-*/agent.<pid>` socket names. OpenSSH 10.1 moved
  them; tranquility (Debian 13) runs 10.0.
- `ssh-agent-here` is Linux-only (`ss`, `/proc`).
