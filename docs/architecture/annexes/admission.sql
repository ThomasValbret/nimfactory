-- Modèle réduit pour le test de concurrence F0, hors base de production.
-- Toutes les valeurs testées tiennent dans un entier SQLite signé.
PRAGMA foreign_keys=ON;

CREATE TABLE projects(
  project TEXT PRIMARY KEY NOT NULL,
  revision INTEGER NOT NULL CHECK(revision>=0),
  ceiling INTEGER NOT NULL CHECK(ceiling>=0),
  held INTEGER NOT NULL DEFAULT 0 CHECK(held>=0),
  spent INTEGER NOT NULL DEFAULT 0 CHECK(spent>=0),
  CHECK(spent<=ceiling AND held<=ceiling-spent)
) STRICT;

CREATE TABLE commands(
  project TEXT NOT NULL REFERENCES projects(project),
  command_id TEXT NOT NULL,
  actor TEXT NOT NULL,
  body_hash TEXT NOT NULL,
  receipt TEXT NOT NULL,
  PRIMARY KEY(project, command_id)
) STRICT;

CREATE TABLE effects(
  effect_id TEXT PRIMARY KEY NOT NULL,
  project TEXT NOT NULL,
  command_id TEXT NOT NULL,
  ordinal INTEGER NOT NULL CHECK(ordinal>=0),
  epoch INTEGER NOT NULL CHECK(epoch>=1),
  held INTEGER NOT NULL CHECK(held>=0),
  state TEXT NOT NULL CHECK(state IN
    ('planned','reserved','dispatched','unknown','settled','released')),
  FOREIGN KEY(project, command_id) REFERENCES commands(project, command_id),
  UNIQUE(project, command_id, ordinal)
) STRICT;
