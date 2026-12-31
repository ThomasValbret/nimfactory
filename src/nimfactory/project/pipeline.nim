## Public project services. All frontends use the same bounded run coordinator.
import ../contracts/ports
import ./pipeline_runtime
export pipeline_runtime except projectRun, projectRunRecovering

proc projectRun*(store: RunStore; req: ProjectRequest): ProjectReport =
  projectRunRecovering(store, req)
