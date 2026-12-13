## Team coordination: the intent board

Several people are working on this repository at the same time, each with
their own coding agent. A shared board records what each agent is doing.

- If your harness runs the hooks in this repository, the board's contents are
  added to your context when a prompt arrives. Read them before you edit.
- If you see no board contents, run `tools/board list` before starting a task,
  and `tools/board claim "one-line description of the task"` once you start
  (400 characters at most; a longer one is refused, not shortened).
- If the task would build or change the same feature or behaviour a teammate
  is working on, or make a design decision that contradicts theirs, tell your
  user which teammate and what overlaps before you start. Do not try to
  resolve it yourself. Touching the same files as a teammate is fine.
- Commit and push small changes often. An entry that lists uncommitted files
  or commits not pushed describes work you cannot see in git yet.
