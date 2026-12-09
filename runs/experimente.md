# Experimente

Automatisch erzeugt von scripts\run_experiment.ps1. Werte als Anteil (0.8090 = 80,90 %).

| Lauf | Layers | Epochen | Batch | LR | Loss | val_acc | Float Test | Float nach Rescale | INT8 Test | INT8 = Float | Notiz |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 2026-12-09_1410_10-6-1_e15 | 10,6,1 | 15 | 256 | 0.001 | 0.1755 | 0.9292 | 0.8090 | 0.8637 | 0.8609 | 0.9928 | Baseline, manuell gelaufen; Checkpoint: artifacts\nids_mlp_15ep.pt |
