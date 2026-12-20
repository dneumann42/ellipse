# uisnap

Visual builder for Nim UI code in the ellipse widget DSL. You snap
widgets together on a live canvas; uisnap edits the project's .nim
source underneath. The editor also opens the project’s Nim modules for
editing application logic and views.

## Layout

Docked editor (ellipse dock widget) with a toolbar above the dock:

- **Toolbar** (above the dock, not a pane) — icon-only **File** menu
  (New/Open project, Save, Reset Layout), icon-only **Help** menu
  (Keyboard Shortcuts, About), and a Save icon button (highlighted
  when dirty, tooltip names the action). **Models**, **Project Source**,
  and **Run preview** sit alongside these menus. Status and build output
  live in the Problems pane.
- **Left** — the Widget Finder tree shows one selected project root.
  Use the picker to change roots and **Source** to edit the active
  definition. Expand **Project components** for reusable definitions
  or browse the library categories. Search filters the available
  widgets. Click a library or component row to insert it, or drag it
  onto the canvas.
- **Center** — the canvas: a dumb client rendering the actual project
  app headless (ellipse streaming). Click a widget to select it;
  the selection is outlined in the canvas.
- **Right** — inspector for the selected widget call, with properties,
  event handlers, children, and Nim source. In **Children**, use
  **Select parent** to move the inspector up one level.
- **Bottom** — status, parse errors, build output.

Panes resize with the window: dock zones clamp (without losing your
splitter sizes) when the window gets narrow — tested down to
560x480. Undocking a pane into its own window needs the
`ellipse-overlay` helper next to the executable; `nimble run` /
`nimble app` in this directory build it into `bin/` (the repo-root
`bin/ellipse-overlay` is also found). If it is missing, uisnap says
so in the status line and panes stay docked.

## Code layout (MVC)

- `src/uisnap/model/` — document model and editing ops (pure procs
  on `EditorModel`; headless tests drive these directly)
- `src/uisnap/controller/` — hotload/canvas runtime polling and
  project sessions (open/create)
- `src/uisnap/views/` — one widget per pane; widgets emit semantic
  events and `EditorApp` (the controller widget) routes them to
  model ops. Panes are dock-pane bodies, so undocking works per pane.

## How dropping works

A drop adds the widget as a **child of the selected container**
(appended in flow order — no absolute positioning). Select the base
container first (it is selected when a project opens), drop a
column on it, select that column, then drop Buttons into it.
If a leaf widget is selected, drops go to its parent container.
Clicking the canvas selects the widget under the pointer.
Add **Row** and **Column** from the widget palette to lay out children
horizontally or vertically. Hover over a container on the canvas to
see its outline. The preview gives empty containers a small hover area.

## Projects

UISnap opens a scratch project with its base container selected. You
can add widgets immediately while the live preview builds. **Save
project…** lets you choose a new folder and writes the entire project.
Scratch changes are discarded when you close UISnap without saving.

Use the **File** menu (**New Project…** / **Open Project…**) to open
an existing project or create another one.
Leave the parent folder blank to create a named scratch project.
Generated projects contain these files.

    <name>/
      ellipse.nif, <name>.nimble, config.nims
      src/<mod>.nim            entry: plugin App -> RootView(state)
      src/<mod>/state.nim      AppState and project models (fields you add
                               are saved/restored across rebuilds)
      src/<mod>/views.nim      RootView + BaseContainer widgets

RootView's body is a single BaseContainer — the base container
everything else is built into. It cannot be deleted.

CLI equivalents:

    uisnap --project <dir>
    uisnap --new <name>
    uisnap --new <name> --parent <dir>

## Models, widgets, and logic

1. Open **Models** to edit `AppState` or choose **New model**. Add named,
   typed fields. You can pick project types and common Nim types or enter
   a type expression such as `seq[TodoItem]`. New models go in the
   generated state module when one is present.
2. Open **New Widget…** or **Edit Widget…** and use **Params** to select a
   model as a parameter type. Turn on **var** if the widget needs to
   mutate the model. The form adds imports for unambiguous exported types
   from other project modules. Inserting the widget from the finder uses
   a compatible model parameter from the enclosing widget when available.
3. Write the widget body and handlers in the widget form. Use **Project
   Source** to open any project Nim module, edit the entry point or views,
   or create a module for shared procedures. **Save source** checks Nim
   syntax and sends the changes to the live builder.
4. Press **F2** in Project Source or a widget body or handler to complete
   a project type or a field on a known model parameter. Press Enter to
   insert the first suggestion or click another one.
5. Choose **Run preview** to type into and click the running app in the
   canvas. Choose **Design** to return to canvas selection.

The Models form edits plain value and reference objects. Use Project
Source for generic, inherited, or variant declarations and for code
inside loops and conditionals.

## Live rebuild + state

Scratch projects keep their editable files in memory. The compiler
uses a disposable preview workspace with a RAM-backed source directory
when available. UISnap removes the workspace when you save, switch
projects, or exit. Projects with a saved folder autosave their edits.

The hotload supervisor rebuilds and restarts the headless preview
when you edit. The bridge plugin in the generated
app is asked to shut down via plugnim's reload lifecycle
(stop(ShutdownReload)): its unload hook saves AppState, the new
process's reload hook restores it — so app state survives rebuilds.
A failed build leaves the previous version running. Editing again
retries the build. Build output lands in the Problems pane.

## Editing rules

- **Your project files** are fully editable: call sites, props,
  events, children, and definitions of project widgets.
- **Standard library widgets are read-only.** You can use them and
  edit how you call them, but their definitions show as metadata
  (module, category, params, events) with no editing.
- Enter text properties as plain text. UISnap adds the Nim quotes
  and escapes punctuation automatically. Boolean properties use
  switches, and numeric fields only apply valid numbers.
- Inspector edits apply together after half a second without changes.
  Selecting another node or saving finishes pending edits immediately.
  Rejected values stay editable while you remain on the same node.
- Use the Source tab for expressions and properties that require Nim
  code. Invalid Nim syntax is rejected before it changes the document.
- Widgets may declare parameter defaults (opt-in, standard Nim
  defaults in the widget head). Inserted calls omit defaulted
  params - the widget's default fills them in - and the inspector
  shows the declared default as the current value when a call site
  doesn't override it. Manual code never has to spell defaults out.
- Untouched regions of edited files keep their original bytes
  (NIF roundtrip in ellipse/uisnap).

## Tests

    nimble test         # headless editor-glue tests
    nimble renderTest   # offscreen paint and editor interaction tests
    nimble todoUiTest   # build a todo app through the editor and run it

## Known limits

- Only widgets with explicit ids (most Focusable widgets, project
  widgets) can be click-selected/outlined on the canvas; plain
  layout containers select via their nearest id-bearing ancestor or
  the inspector’s Children tab.
- Edit loop and conditional bodies in the widget form or Project Source.
  The visual tree treats those statements as source blocks.
- Generated projects assume the sibling ../ellipse checkout layout
  (same as ellipse/tool templates).
