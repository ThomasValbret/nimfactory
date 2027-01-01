"""Optional independent tail of the unreferenced test sources for a busy machine."""
from main_native_extra import *
tail=[src for src,refs in ci_sources().items() if not refs][-5:]
for src in reversed(tail):
 unit(src,opts='--parallelBuild:2 --nimcache:build/nimcache-tail')
