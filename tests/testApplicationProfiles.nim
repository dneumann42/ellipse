import ellipse/applications

type
  Settings = object
    volume: int
    muted: bool

plugin ProfileAccess:
  proc load(profiles: var GameProfileManager, appData: var ApplicationDataManager, config: ApplicationConfig) {.order: 10.} =
    doAssert config.applicationId == "testApplicationProfiles"
    doAssert config.title == "Profile Smoke Test"
    doAssert profiles.applicationId == "testApplicationProfiles"
    doAssert profiles.format == Nif
    doAssert appData.applicationId == "testApplicationProfiles"
    doAssert appData.format == Nif
    discard registerSchema[Settings](appData.schemas(), "uiSettings", 1)
    discard registerSchema[Settings](profiles.schemas(), "settings", 1)
    appData.saveSection("uiSettings", Settings(volume: 8, muted: true))
    doAssert appData.loadSection("uiSettings", Settings) == Settings(volume: 8, muted: true)
    var active =
      if profiles.profileExists("Smoke"):
        profiles.loadProfile("Smoke")
      else:
        profiles.createProfile("Smoke")
    active = profiles.saveSection(active, "settings", Settings(volume: 3, muted: false))
    doAssert profiles.loadSection(active, "settings", Settings) == Settings(volume: 3, muted: false)

  proc draw(app: var Application, profiles: var GameProfileManager, appData: var ApplicationDataManager) =
    doAssert profiles.profileExists("Smoke")
    doAssert profiles.gameProfiles.len == 1
    doAssert profiles.loadSection(profiles.gameProfiles[0], "settings", Settings) == Settings(volume: 3, muted: false)
    doAssert appData.sections() == @["uiSettings"]
    doAssert appData.loadSection("uiSettings", Settings) == Settings(volume: 8, muted: true)
    profiles.deleteProfile("Smoke")
    doAssert not profiles.profileExists("Smoke")
    doAssert appData.loadSection("uiSettings", Settings) == Settings(volume: 8, muted: true)
    appData.deleteSection("uiSettings")
    doAssert not appData.hasSection("uiSettings")
    app.stop()

when isMainModule:
  startApplication(ApplicationConfig(applicationId: "testApplicationProfiles", title: "Profile Smoke Test", size: vec2(1280, 720)))