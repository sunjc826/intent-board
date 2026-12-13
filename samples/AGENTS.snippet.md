## Team coordination: the intent board

Several people are working on this repository at the same time, each with
their own coding agent. A shared board records what each agent is doing.

- If your harness runs the hooks in this repository, the board's contents are
  added to your context when a prompt arrives. Read them before you edit.
- If you see no board contents, run `tools/board list` before starting a task,
  and `tools/board claim "one-line description of the task"` once you start.
- Commit and push small changes often. An entry marked "changes not committed
  yet" means those files differ from what you can see in git.

### Our policy for overlapping work

Edit this section to suit the team. It takes priority over the defaults the
board prints.

- If the task would build or change the same feature or behaviour a teammate
  is working on, or would make a design decision that contradicts theirs,
  stop and tell your user which teammate and what overlaps. Do not try to
  resolve it yourself.
- Editing a file a teammate also has changes in is fine when the edits are to
  different parts. Keep such changes small, and tell your user if a merge
  looks likely to be awkward.
