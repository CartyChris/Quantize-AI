#!/usr/bin/env python3
"""Quantize AI — runs `mlx_lm.lora` unchanged, reporting progress as JSON through its training callback
(so the app never depends on mlx-lm's console formatting)."""
import json
import sys

import mlx_lm.lora as lora
from mlx_lm.tuner.trainer import TrainingCallback


def emit(event, **kw):
    print("\nQAI " + json.dumps({"event": event, **kw}), flush=True)


class Report(TrainingCallback):
    def on_train_loss_report(self, info):
        emit("train", iter=int(info.get("iteration", 0)), loss=float(info.get("train_loss", 0)), peak=float(info.get("peak_memory", 0) or 0))

    def on_val_loss_report(self, info):
        # mlx-lm reports validation before taking the step, as iteration - 1.
        emit("val", iter=int(info.get("iteration", 0)), loss=float(info.get("val_loss", 0)))


# run() replaces whatever callback it is given with get_reporting_callbacks(...), so that is the seam to use.
lora.get_reporting_callbacks = lambda *a, **k: Report()
sys.argv[0] = "mlx_lm.lora"
lora.main()
