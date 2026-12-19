import std/[strutils, strformat]
import ellipse/ui/widgets

const
  roleNames* = ["Engineer", "Designer", "Product manager", "Support", "Contractor"]
  teamNames* = ["Platform", "Renderer", "Widgets", "Tooling"]
  accessNames = ["Source code", "CI pipelines", "Production", "Billing", "Analytics"]

type
  Member* = object
    name*, email*, bio*: string
    role*, team*: int
    access*: Selection
    hours*: int
    rate*: float
    admin*, remote*, welcome*: bool

  MemberForm* = object
    draft*: Member
    agreed*, tried*: bool

proc reset*(form: var MemberForm) =
  form = MemberForm(draft: Member(team: -1, access: {0}, hours: 40,
                                  rate: 85.0, welcome: true))

proc validation*(form: MemberForm): seq[string] =
  let person = form.draft
  if person.name.strip.len == 0: result.add "A name is required."
  let at = person.email.find('@')
  if at < 1 or person.email.find('.', at + 2) < 0 or
      ' ' in person.email or person.email.endsWith("."):
    result.add "Enter a valid email address."
  if person.team notin 0 ..< teamNames.len: result.add "Pick a team."
  if person.access == {}: result.add "Grant at least one access area."
  if person.role == 4 and person.hours > 30: result.add "Contractors are capped at 30 hours per week."
  if not form.agreed: result.add "Confirm the member's details."

widget MemberFields(ui: var WidgetUi, form: var MemberForm) -> WidgetNode:
  var groups = @[
    Label(ui, "Everything below is a draft until you press Add member.", size = 14, muted = true),
    row([Labeled(ui, "Full name", TextField(widgetId("form/name"), ui, form.draft.name, "Grace Hopper")),
         Labeled(ui, "Email", TextField(widgetId("form/email"), ui, form.draft.email, "grace@example.com"))],
        gap = 12'px, align = AlignStart),
    row([Labeled(ui, "Role", ComboBox(widgetId("form/role"), ui, "form/role",
                                      roleNames, form.draft.role)),
         Labeled(ui, "Team", ComboBox(widgetId("form/team"), ui, "form/team",
                                      teamNames, form.draft.team, "Choose a team"))],
        gap = 12'px, align = AlignStart),
    Labeled(ui, "Access areas", MultiSelect(widgetId("form/access"), ui, "form/access",
                                            accessNames, form.draft.access)),
    row([Labeled(ui, "Hours / week", IntNumberField(ui, "form/hours", form.draft.hours, 1, 1, 60)),
         Labeled(ui, "Hourly rate", NumberField(widgetId("form/rate"), ui, "form/rate",
                                                form.draft.rate, 5.0, 0.0, 500.0)),
         Label(ui, &"Weekly cost: ${form.draft.rate * float(form.draft.hours):.2f}", size = 14)],
        gap = 12'px, align = AlignCenter),
    row([Switch(widgetId("form/admin"), ui, "Administrator", form.draft.admin),
         Switch(widgetId("form/remote"), ui, "Remote", form.draft.remote)], gap = 16'px),
    Labeled(ui, "Bio", MultilineField(widgetId("form/bio"), ui, form.draft.bio, "A few lines for the team page...")),
    Checkbox(widgetId("form/welcome"), ui, "Send a welcome email", form.draft.welcome),
    Checkbox(widgetId("form/agree"), ui, "I've checked this person's details with them", form.agreed)]
  if form.tried:
    for message in form.validation():
      let node = ui.gui.build:
        box(WidgetId(), height = 22'px):
          ui.textPaint(message, 14, ui.theme.danger)
      groups.add node
  column(groups, gap = 5'px)
