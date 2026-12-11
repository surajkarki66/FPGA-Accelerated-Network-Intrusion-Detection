# Experimente

Automatisch erzeugt von scripts\run_experiment.ps1. Werte als Anteil (0.8090 = 80,90 %).

| Lauf | Layers | Epochen | Batch | LR | Loss | val_acc | Float Test | Float nach Rescale | INT8 Test | INT8 = Float | Notiz |
|---|---|---|---|---|---|---|---|---|---|---|---|
| 2026-12-09_1410_10-6-1_e15 | 10,6,1 | 15 | 256 | 0.001 | 0.1755 | 0.9292 | 0.8090 | 0.8637 | 0.8609 | 0.9928 | Baseline, manuell gelaufen; Checkpoint: artifacts\nids_mlp_15ep.pt |
| 2026-12-09_1422_10-6-1_manuell | 10,6,1 | ? | 256 | 0.001 | ? | ? | ? | 0.8297 | 0.8369 | 0.9832 | zweiter manueller Lauf, Epochen nicht notiert |
| 2026-12-10_0941_10-6-1_e40 | 10,6,1 | 40 | 256 | 0.001 | 0.1709 | 0.9317 | 0.8187 | 0.8732 | 0.8681 | 0.9868 | Skript brach nach INT8-Check ab (Encoding), Ordner nachtraeglich vervollstaendigt |
| 2026-12-10_1626_10-6-1_e20 | 10,6,1 | 20 | 256 | 0.001 | 0.1705 | 0.9299 | 0.8095 | 0.8658 | 0.8653 | 0.9955 | Wiederholung 1 |
| 2026-12-10_1628_10-6-1_e20 | 10,6,1 | 20 | 256 | 0.001 | 0.1579 | 0.9320 | 0.8208 | 0.8523 | 0.8314 | 0.9671 | Wiederholung 2 |
| 2026-12-10_1629_10-16-1_e20 | 10,16,1 | 20 | 256 | 0.001 | 0.1652 | 0.9338 | 0.8185 | 0.8169 | 0.8157 | 0.9949 | breiter |
| 2026-12-10_1631_10-32-16-1_e20 | 10,32,16,1 | 20 | 256 | 0.001 | 0.1316 | 0.9360 | 0.8271 | 0.7843 | 0.7845 | 0.9995 | tiefer |
