# Prefer local NimAgent sources during development.
# Override with -d:nimagentSrc=/path or env-free relative vendor pin.
switch("path", "src")
switch("threads", "on")
when not defined(js):
  switch("define", "ssl")

const nimagentSrc {.strdefine.}: string = "vendor/NimAgentLibrary/src"
switch("path", nimagentSrc)

const nimgraphSrc {.strdefine.}: string = "vendor/nimgraph/src"
switch("path", nimgraphSrc)
