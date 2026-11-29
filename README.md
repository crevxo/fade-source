# Fade

A menu bar to-do list for macOS. Finished tasks delete themselves after a
delay you choose.

## Using it

Click the menu bar icon. Type a task, hit Return. Click the circle to check
something off -- it slides into **Completed** with a small countdown showing
how long until it disappears on its own.

The gear menu holds the settings:

- **Finished tasks disappear** -- never / 1 hour / 6 hours / 24 hours / 3 days / 1 week
- **Show count in menu bar**
- **Open at login**

Hovering an unfinished task reveals a **flag** to set its priority and **✕** to
delete it immediately. Completed tasks only get the ✕.

Unfinished tasks can also be dragged to reorder them within their priority
level -- a line shows where the task will land.

## Priority

Three levels. High rises to the top of the list and carries an orange stripe;
low sits at the bottom in dimmer text; normal shows nothing.

Within one level, tasks stay in the order you added them.

Dragging moves a task within its own priority level. Priority still wins on
sort, so dragging a normal task above a high-priority one leaves it at the top
of the normal group rather than the top of the list.

## Building

```bash
./build.sh                       # produces build/Fade.app
cp -R build/Fade.app /Applications/
```

Requires Xcode's Swift toolchain. The app is ad-hoc signed, so it runs on
this Mac only. Distributing it would need a real Developer ID certificate.

## Where things live

| What | Where |
|---|---|
| Your tasks | `~/Library/Application Support/Fade/tasks.json` |
| Settings | macOS preferences, `com.santiagohernandez.fade` |

Tasks are plain JSON, readable and editable by hand.

## How the auto-delete works

Each task records when it was checked off. Every 30 seconds the app drops any
completed task whose age passes the limit, then rewrites the JSON file. If the
app isn't running, nothing is deleted; it catches up on next launch.

Un-checking a task clears its completion time, so it stops counting down.
