import ./applications
import ./ui/widgets
import ./tool/views
import ./tool/projects

plugin EllipseTool:
  var tool = initTool()

  proc load(tool: var Tool, app: var Application,
            appData: var ApplicationDataManager,
            config: ApplicationConfig) {.order: 10.} =
    tool.window = app.window
    discard registerProjectSchema(appData)
    tool.projects := loadProjects(appData)
    tool.note("Ready")

  proc draw(ui: var WidgetUi, root: var WidgetNode, tool: var Tool,
            appData: var ApplicationDataManager) =
    pollFolderDialogs(ui, tool, appData)
    root = ui.gui.build:
      ToolApp(ui, tool, appData)

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "ellipse-tool",
    title: "Ellipse Tool", size: vec2(1100, 720)))
