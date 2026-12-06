"""Ground-truth helpers still line up with the ROADWork label file."""
from eval.scoring import gt_label, prf


def test_prf():
    p, r, f = prf(1, 1, 0)
    assert p == 0.5 and r == 1.0 and f == 0.667


def test_known_seconds_from_the_label_file():
    assert gt_label("c01", 2.2) == 0
    assert gt_label("c01", 6.1) == 1
    assert gt_label("c01", 0.2) is None
