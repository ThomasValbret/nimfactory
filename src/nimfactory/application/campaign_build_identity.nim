## Build identity is resolved from Git even when Nim evaluates this module from
## its own directory. Root-anchored pathspecs are essential to detect dirty code.
import std/strutils

const
  CampaignSourceSha* = staticExec("git rev-parse HEAD").strip
  CampaignSourceTree* = staticExec("git rev-parse HEAD^{tree}").strip
  CampaignSourceStatus = gorgeEx("git status --porcelain --untracked-files=all -- ':(top)src' ':(top)config.nims' ':(top)SOURCE_REVISION'")
  CampaignBuildClean* = CampaignSourceStatus.exitCode == 0 and
    CampaignSourceStatus.output.strip.len == 0
