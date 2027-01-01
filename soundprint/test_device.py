"""Tests for choosing the GPU (run with: python3 -m unittest test_device). Needs no GPU or torch;
when torch is installed, the check itself is tried on the CPU."""

import types
import unittest
from unittest import mock

import device


def fake(cuda=False, hip=None, xpus=None):
    """A stand-in for torch; xpus are Intel GPUs as (name, execution units)."""
    ns = types.SimpleNamespace
    t = ns(cuda=ns(is_available=lambda: cuda), version=ns(hip=hip))
    if xpus is not None:
        t.xpu = ns(is_available=lambda: bool(xpus), device_count=lambda: len(xpus),
                   get_device_properties=lambda i: ns(name=xpus[i][0], gpu_eu_count=xpus[i][1]))
    return t


def fine(torch, d):
    pass


class PickTest(unittest.TestCase):
    def test_nvidia_amd_and_cpu(self):
        self.assertEqual(device.pick(fake(cuda=True)), ("cuda", "GPU (CUDA)"))
        self.assertEqual(device.pick(fake(cuda=True, hip="10.2")), ("cuda", "GPU (ROCm 10.2)"))
        self.assertEqual(device.pick(fake()), ("cpu", "CPU"))
        self.assertEqual(device.pick(fake(xpus=[])), ("cpu", "CPU"))

    def test_intel_takes_the_largest(self):
        t = fake(xpus=[("UHD Graphics 770", 32), ("Arc B580", 160)])
        self.assertEqual(device.pick(t, fine), ("xpu:1", "GPU (Intel Arc B580)"))

    def test_intel_that_fails_the_check(self):
        def check(torch, d):
            if d == "xpu:1":
                raise RuntimeError("no kernel")
        t = fake(xpus=[("A", 32), ("B", 160)])
        with self.assertLogs("soundprint", "WARNING") as logs:
            self.assertEqual(device.pick(t, check), ("xpu:0", "GPU (Intel A)"))
        self.assertIn("not using B: no kernel", logs.output[0])

        def broken(torch, d):
            raise RuntimeError("no kernel")
        with self.assertLogs("soundprint", "WARNING"):
            self.assertEqual(device.pick(t, broken), ("cpu", "CPU"))


class FasterTest(unittest.TestCase):
    def test_only_a_gpu_that_beats_the_cpu(self):
        seconds = {"xpu:0": 0.0004, "cpu": 0.0025}
        device.faster(None, "xpu:0", lambda torch, d: seconds[d])
        seconds["xpu:0"] = 0.4087  # a UHD 770 with oneDNN 3.14, beside a Core i7-13700K
        with self.assertRaisesRegex(RuntimeError, r"slower than the CPU \(408\.7 ms .* 2\.5 ms\)"):
            device.faster(None, "xpu:0", lambda torch, d: seconds[d])

    def test_slow_gpu_leaves_the_cpu(self):
        t = fake(xpus=[("UHD Graphics 770", 32)])
        with mock.patch.object(device, "works"), \
                mock.patch.object(device, "matmul_seconds", lambda torch, d: 0.0025 if d == "cpu" else 0.4087), \
                self.assertLogs("soundprint", "WARNING") as logs:
            self.assertEqual(device.pick(t), ("cpu", "CPU"))
        self.assertIn("not using UHD Graphics 770: it's slower than the CPU", logs.output[0])


class WorksTest(unittest.TestCase):
    def setUp(self):
        try:
            import torch
        except ImportError:
            self.skipTest("torch isn't installed")
        self.torch = torch

    def test_times_a_matrix_product(self):
        self.assertTrue(0 < device.matmul_seconds(self.torch, "cpu") < 10)

    def test_right_and_wrong_answers(self):
        device.works(self.torch, "cpu")
        half = self.torch.Tensor.half
        for wrong in (lambda t: half(t) * 1.5, lambda t: half(t) * float("nan")):
            self.torch.Tensor.half = wrong
            try:
                with self.assertRaisesRegex(RuntimeError, "wrong"):
                    device.works(self.torch, "cpu")
            finally:
                self.torch.Tensor.half = half


if __name__ == "__main__":
    unittest.main()
