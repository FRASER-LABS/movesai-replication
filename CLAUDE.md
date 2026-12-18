# MOVESAI replication: notes for AI agents

See [`AGENTS.md`](AGENTS.md). It holds the repository map, the three replication levels and the rules; they apply
to every agent.

Load one skill, the front door, for every request:
[`movesai-replication`](.claude/skills/movesai-replication/SKILL.md). It asks what the reader wants and opens
one of the others; you do not pick among them yourself.

## Skills

| Skill | Use it for |
|---|---|
| [`movesai-replication`](.claude/skills/movesai-replication/SKILL.md) | the front door: any replication request |
| [`check-the-numbers`](.claude/skills/check-the-numbers/SKILL.md) | level 1: rebuild the paper's numbers offline |
| [`score-the-models`](.claude/skills/score-the-models/SKILL.md) | level 2: score the published emissions models |
| [`retrain-emissions`](.claude/skills/retrain-emissions/SKILL.md) | level 3: refit an emissions model |
| [`activity-model`](.claude/skills/activity-model/SKILL.md) | the activity model, any level |
| [`troubleshoot`](.claude/skills/troubleshoot/SKILL.md) | something failed or numbers differ |

## Where each fact lives

| Fact | Home |
|---|---|
| The three levels | [`docs/REPLICATION_LEVELS.md`](docs/REPLICATION_LEVELS.md) |
| What differs from the paper | [`docs/KNOWN_DIFFERENCES.md`](docs/KNOWN_DIFFERENCES.md) |
| Data files, hashes, columns | [`data/README.md`](data/README.md), [`data/DATA_DICTIONARY.md`](data/DATA_DICTIONARY.md) |
| Emissions model and training | [`01_emissions/README.md`](01_emissions/README.md) |
| Activity model | [`02_activity/README.md`](02_activity/README.md), [`models/activity/README.md`](models/activity/README.md) |
| Paper scripts and records | [`03_paper/README.md`](03_paper/README.md) |
