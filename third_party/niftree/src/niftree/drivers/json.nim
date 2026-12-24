## JSON driver: the simple-grammar reference driver.

import ../[tree, driver, grammar, simpledriver, render]

const JsonGrammar* = """
(grammar
  (name "json")
  (root value)
  (tokens
    (token ws (whitespace))
    (token comment (linecomment "//"))
    (token blockcomment (blockcomment "/*" "*/"))
    (token string (string))
    (token number (number))
    (token keyword (literal "true" "false" "null"))
    (token punct (literal "\7B" "\7D" "\5B" "\5D" "," ":")))
  (rules
    (rule value (choice object array string number keyword))
    (rule object (seq "\7B" (opt (repeat pair (sep ","))) "\7D"))
    (rule pair (seq (field key string) ":" (field value value)))
    (rule array (seq "\5B" (opt (repeat value (sep ","))) "\5D")))
  (captures (string "\40string") (number "\40number") (keyword "\40constant"))
  (folds object array))
"""

const JsonHighlightQuery* = """
(query
  (field "key" (capture (string) "\40property"))
  (capture (string) "\40string")
  (capture (number) "\40number")
  (capture (keyword) "\40constant")
  (capture "\7B" "\40punctuation")
  (capture "\7D" "\40punctuation")
  (capture "\5B" "\40punctuation")
  (capture "\5D" "\40punctuation")
  (capture "," "\40punctuation")
  (capture ":" "\40punctuation"))
"""

proc registerJsonDriver*() =
  let g = loadGrammar(JsonGrammar)
  let d = makeSimpleDriver(g, [".json", ".jsonc"], ["json", "jsonc"])
  d.highlightQuery = JsonHighlightQuery
  let baseCapture = d.captureOf
  d.captureOf = proc(n: Node): string {.closure.} =
    if n.field == "key" and n.nodeType == "string":
      result = "@property"
      return
    result = baseCapture(n)
  d.render = proc(n: Node): string {.closure.} =
    result = renderJson(n)
  d.complete = proc(ctx: CompletionContext): seq[CompletionItem] {.closure.} =
    # Statement-slot forms; trial validation in the editor keeps only
    # the forms this position accepts (a pair inside an object, an
    # element inside an array, a bare value at the root).
    if ctx.slot == skStatement:
      result.add CompletionItem(label: "\"key\": value", kind: ckForm,
        detail: "form", insertText: "\"key\": 0", caretOffset: 1, boost: 50)
      result.add CompletionItem(label: "value", kind: ckForm,
        detail: "form", insertText: "0", caretOffset: -1, boost: 40)
      result.add CompletionItem(label: "string", kind: ckForm,
        detail: "form", insertText: "\"text\"", caretOffset: 1, boost: 30)
  registerDriver(d)

proc jsonGrammar*(): Grammar =
  result = loadGrammar(JsonGrammar)
