"""Detect individual photos on a flatbed scan, straighten and crop each one."""
from __future__ import annotations

import cv2
import numpy as np


def _order_points(pts: np.ndarray) -> np.ndarray:
    """Return the 4 points as top-left, top-right, bottom-right, bottom-left."""
    rect = np.zeros((4, 2), dtype="float32")
    s = pts.sum(axis=1)
    rect[0] = pts[np.argmin(s)]
    rect[2] = pts[np.argmax(s)]
    d = np.diff(pts, axis=1).ravel()
    rect[1] = pts[np.argmin(d)]
    rect[3] = pts[np.argmax(d)]
    return rect


def _sort_reading_order(boxes: list[np.ndarray]) -> list[np.ndarray]:
    """Sort boxes left-to-right, top-to-bottom (row banding)."""
    if not boxes:
        return boxes
    heights = [max(np.linalg.norm(b[1] - b[0]), np.linalg.norm(b[3] - b[0])) for b in boxes]
    tol = float(np.median(heights)) * 0.6 or 50.0
    keyed = []
    for b in boxes:
        cy = float(b[:, 1].mean())
        cx = float(b[:, 0].mean())
        keyed.append((round(cy / tol), cx, b))
    keyed.sort(key=lambda t: (t[0], t[1]))
    return [b for _, _, b in keyed]


def _central_gap(activity: np.ndarray) -> tuple[int, int] | None:
    """Find a clear, central low-foreground band in a 1D projection."""
    length = len(activity)
    peak = float(np.percentile(activity, 95))
    if length < 20 or peak < 1:
        return None

    quiet = activity <= max(1.0, peak * 0.08)
    edges = np.diff(np.pad(quiet.astype(np.int8), (1, 1)))
    starts = np.flatnonzero(edges == 1)
    ends = np.flatnonzero(edges == -1)
    min_width = max(3, int(round(length * 0.002)))
    candidates = []
    for start, end in zip(starts, ends):
        width = int(end - start)
        center = (start + end) / 2
        if width < min_width or not 0.22 * length <= center <= 0.78 * length:
            continue
        mean_activity = float(np.mean(activity[start:end])) / peak
        candidates.append((mean_activity, -width, abs(center - length / 2), start, end))
    if not candidates:
        return None

    _, _, _, start, end = min(candidates)
    return int(start), int(end)


def _grid_boxes(mask: np.ndarray, scale: float,
                min_area_frac: float) -> list[np.ndarray]:
    """Recover a 2x2 photo layout when clear gutters are visible in projection."""
    height, width = mask.shape
    x_gap = _central_gap(np.count_nonzero(mask, axis=0))
    y_gap = _central_gap(np.count_nonzero(mask, axis=1))
    if not x_gap or not y_gap:
        return []

    x_cut = (x_gap[0] + x_gap[1]) // 2
    y_cut = (y_gap[0] + y_gap[1]) // 2
    x_ranges = [(0, x_cut), (x_cut, width)]
    y_ranges = [(0, y_cut), (y_cut, height)]
    total = float(height * width)
    boxes = []

    for y0, y1 in y_ranges:
        for x0, x1 in x_ranges:
            points = cv2.findNonZero(mask[y0:y1, x0:x1])
            if points is None:
                return []
            points = points.reshape(-1, 2).astype("float32")
            rect = cv2.minAreaRect(points)
            rw, rh = rect[1]
            cell_w, cell_h = x1 - x0, y1 - y0
            rect_area = float(rw * rh)
            if (rw < cell_w * 0.35 or rh < cell_h * 0.35
                    or rect_area < total * min_area_frac * 0.8
                    or rect_area > cell_w * cell_h * 1.05):
                return []

            corners = cv2.boxPoints(rect)
            corners += np.array([x0, y0], dtype="float32")
            boxes.append(_order_points(corners) / scale)

    return _sort_reading_order(boxes)


def _white_line_band(gray: np.ndarray, axis: int, min_width: int = 5,
                     coverage_threshold: float = 0.985,
                     white_threshold: int = 235
                     ) -> tuple[int, int] | None:
    """Find a central full-length white separator, measured at scan resolution."""
    white = gray >= white_threshold
    coverage = np.mean(white, axis=axis)
    line = coverage >= coverage_threshold
    edges = np.diff(np.pad(line.astype(np.int8), (1, 1)))
    starts = np.flatnonzero(edges == 1)
    ends = np.flatnonzero(edges == -1)
    length = len(coverage)
    candidates = []
    for start, end in zip(starts, ends):
        center = (start + end) / 2
        if end - start < min_width or not 0.2 * length <= center <= 0.8 * length:
            continue
        candidates.append((abs(center - length / 2), -(end - start), start, end))
    if not candidates:
        return None
    _, _, start, end = min(candidates)
    return int(start), int(end)


def _trim_white_edges(gray: np.ndarray, bounds: tuple[int, int, int, int]
                      ) -> tuple[int, int, int, int]:
    """Remove continuous scanner-white strips from the outside of a photo cell."""
    x0, y0, x1, y1 = bounds
    crop = gray[y0:y1, x0:x1] >= 235

    def edge_run(profile: np.ndarray) -> int:
        edges = np.diff(np.pad((profile >= 0.985).astype(np.int8), (1, 1)))
        starts = np.flatnonzero(edges == 1)
        ends = np.flatnonzero(edges == -1)
        for start, end in zip(starts, ends):
            if start == 0:
                return int(end) if end - start >= 5 else 0
        return 0

    left = edge_run(np.mean(crop, axis=0))
    right = edge_run(np.mean(crop[:, ::-1], axis=0))
    top = edge_run(np.mean(crop, axis=1))
    bottom = edge_run(np.mean(crop[::-1, :], axis=1))
    return x0 + left, y0 + top, x1 - right, y1 - bottom


def _white_grid_boxes(bgr: np.ndarray, min_area_frac: float) -> list[np.ndarray]:
    """Split a 2x2 scan at full-length white lines at least five pixels wide."""
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
    height, width = gray.shape
    total = float(height * width)

    # Try the strict threshold first, then tolerate shading in continuous gutters.
    for coverage_threshold, white_threshold in ((0.985, 235), (0.90, 220)):
        x_gap = _white_line_band(
            gray, axis=0, coverage_threshold=coverage_threshold,
            white_threshold=white_threshold)
        y_gap = _white_line_band(
            gray, axis=1, coverage_threshold=coverage_threshold,
            white_threshold=white_threshold)
        if not x_gap or not y_gap:
            continue

        x_ranges = [(0, x_gap[0]), (x_gap[1], width)]
        y_ranges = [(0, y_gap[0]), (y_gap[1], height)]
        boxes = []
        valid = True

        for y0, y1 in y_ranges:
            for x0, x1 in x_ranges:
                x0, y0, x1, y1 = _trim_white_edges(gray, (x0, y0, x1, y1))
                if x1 - x0 < 60 or y1 - y0 < 60:
                    valid = False
                    break
                cell = gray[y0:y1, x0:x1]
                if float(np.mean(cell < 235)) < 0.01:
                    valid = False
                    break
                if float(cell.size) < total * min_area_frac:
                    valid = False
                    break
                boxes.append(np.array([
                    [x0, y0], [x1 - 1, y0], [x1 - 1, y1 - 1], [x0, y1 - 1],
                ], dtype="float32"))
            if not valid:
                break

        if valid and len(boxes) == 4:
            return _sort_reading_order(boxes)
    return []


def _white_component_boxes(bgr: np.ndarray, min_area_frac: float,
                           max_area_frac: float) -> list[np.ndarray]:
    """Find multiple prints as separate regions of non-white scan content."""
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
    mask = np.where(gray < 235, 255, 0).astype("uint8")

    # Remove thin scan marks that can bridge neighboring photos across a gutter.
    kernel = np.ones((3, 3), np.uint8)
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, kernel, iterations=1)
    contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    total = float(gray.shape[0] * gray.shape[1])
    boxes = []

    for contour in contours:
        area = cv2.contourArea(contour)
        if area < total * min_area_frac:
            continue
        rect = cv2.minAreaRect(contour)
        rw, rh = rect[1]
        rect_area = float(rw * rh)
        if rw < 5 or rh < 5 or rect_area > total * max_area_frac:
            continue
        if area / rect_area < 0.3:
            continue
        boxes.append(_order_points(cv2.boxPoints(rect).astype("float32")))

    if len(boxes) < 2:
        return []

    split_boxes = []
    for box in boxes:
        split_boxes.extend(_split_box_at_local_white_gutters(
            gray, box, total, min_area_frac, max_area_frac))
    return _sort_reading_order(split_boxes)


def _photo_box_in_bounds(gray: np.ndarray, bounds: tuple[int, int, int, int],
                         total: float, min_area_frac: float,
                         max_area_frac: float) -> np.ndarray | None:
    """Fit the largest photo-like component inside a candidate split cell."""
    x0, y0, x1, y1 = bounds
    if x1 - x0 < 60 or y1 - y0 < 60:
        return None
    mask = np.where(gray[y0:y1, x0:x1] < 235, 255, 0).astype("uint8")
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN,
                            np.ones((3, 3), np.uint8), iterations=1)
    contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    for contour in sorted(contours, key=cv2.contourArea, reverse=True):
        area = cv2.contourArea(contour)
        if area < total * min_area_frac:
            continue
        rect = cv2.minAreaRect(contour)
        rw, rh = rect[1]
        rect_area = float(rw * rh)
        if (rw < 5 or rh < 5 or rect_area > total * max_area_frac
                or area / rect_area < 0.3):
            continue
        corners = cv2.boxPoints(rect).astype("float32")
        corners += np.array([x0, y0], dtype="float32")
        return _order_points(corners)
    return None


def _split_box_at_local_white_gutters(gray: np.ndarray, box: np.ndarray,
                                      total: float, min_area_frac: float,
                                      max_area_frac: float,
                                      depth: int = 0) -> list[np.ndarray]:
    """Split a merged detection when its own bounds contain a white photo gutter."""
    if depth >= 3:
        return [box]

    height, width = gray.shape
    x0 = max(0, int(np.floor(box[:, 0].min())))
    y0 = max(0, int(np.floor(box[:, 1].min())))
    x1 = min(width, int(np.ceil(box[:, 0].max())) + 1)
    y1 = min(height, int(np.ceil(box[:, 1].max())) + 1)
    region = gray[y0:y1, x0:x1]
    options = []

    for axis in (0, 1):
        gap = _white_line_band(region, axis=axis, coverage_threshold=0.90,
                               white_threshold=220)
        if not gap:
            continue
        start, end = gap
        if axis == 0:
            cells = ((x0, y0, x0 + start, y1),
                     (x0 + end, y0, x1, y1))
            profile = np.mean(region >= 220, axis=0)
        else:
            cells = ((x0, y0, x1, y0 + start),
                     (x0, y0 + end, x1, y1))
            profile = np.mean(region >= 220, axis=1)

        children = [
            _photo_box_in_bounds(gray, cell, total, min_area_frac, max_area_frac)
            for cell in cells
        ]
        if all(child is not None for child in children):
            whiteness = float(np.mean(profile[start:end]))
            options.append((whiteness, end - start, children))

    if not options:
        return [box]
    children = max(options, key=lambda option: (option[0], option[1]))[2]
    return [
        child
        for child_box in children
        for child in _split_box_at_local_white_gutters(
            gray, child_box, total, min_area_frac, max_area_frac, depth + 1)
    ]


def detect_photos(bgr: np.ndarray, min_area_frac: float = 0.012,
                  max_area_frac: float = 0.90) -> list[np.ndarray]:
    """Find photo rectangles on the scan.

    Returns a list of 4x2 float arrays (full-resolution corner coordinates),
    each describing a rotated rectangle around one photo.
    """
    h, w = bgr.shape[:2]
    white_grid = _white_grid_boxes(bgr, min_area_frac)
    if len(white_grid) == 4:
        return white_grid

    white_components = _white_component_boxes(bgr, min_area_frac, max_area_frac)
    if len(white_components) >= 2:
        return white_components

    scale = min(1.0, 1600.0 / max(h, w))
    small = cv2.resize(bgr, (int(w * scale), int(h * scale)), interpolation=cv2.INTER_AREA) if scale < 1 else bgr

    gray = cv2.cvtColor(small, cv2.COLOR_BGR2GRAY)

    # Estimate the lid/background colour from a thin border frame.
    b = max(8, int(min(gray.shape) * 0.03))
    border = np.concatenate([
        gray[:b].ravel(), gray[-b:].ravel(), gray[:, :b].ravel(), gray[:, -b:].ravel(),
    ])
    bg = float(np.median(border))

    diff = cv2.absdiff(gray, np.full_like(gray, int(bg)))
    _, mask = cv2.threshold(diff, 25, 255, cv2.THRESH_BINARY)

    # Don't close the mask: closing bridges the narrow white gutters between
    # adjacent prints, making a 2x2 layout look like one large photo. A small
    # opening removes isolated scanner noise without erasing those gutters.
    k = np.ones((3, 3), np.uint8)
    mask = cv2.morphologyEx(mask, cv2.MORPH_OPEN, k, iterations=1)

    contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    total = float(small.shape[0] * small.shape[1])

    boxes: list[np.ndarray] = []
    for c in contours:
        area = cv2.contourArea(c)
        if area < total * min_area_frac:
            continue
        rect = cv2.minAreaRect(c)
        rw, rh = rect[1]
        if rw < 5 or rh < 5:
            continue
        if area / (rw * rh) < 0.65:            # not rectangular enough
            continue
        if (rw * rh) > total * max_area_frac:  # spans the whole page
            continue
        boxes.append(_order_points(cv2.boxPoints(rect).astype("float32")) / scale)

    if len(boxes) < 2:
        grid = _grid_boxes(mask, scale, min_area_frac)
        if len(grid) == 4:
            return grid
    return _sort_reading_order(boxes)


def extract(bgr: np.ndarray, box: np.ndarray, inset_frac: float = 0.006) -> np.ndarray | None:
    """Perspective-warp one photo to a straight, tightly cropped rectangle."""
    tl, tr, br, bl = box
    wA, wB = np.linalg.norm(br - bl), np.linalg.norm(tr - tl)
    hA, hB = np.linalg.norm(tr - br), np.linalg.norm(tl - bl)
    W, H = int(round(max(wA, wB))), int(round(max(hA, hB)))
    if W < 20 or H < 20:
        return None

    dst = np.array([[0, 0], [W - 1, 0], [W - 1, H - 1], [0, H - 1]], dtype="float32")
    matrix = cv2.getPerspectiveTransform(box.astype("float32"), dst)
    warp = cv2.warpPerspective(bgr, matrix, (W, H), flags=cv2.INTER_CUBIC)

    inset = min(12, max(2, int(round(max(W, H) * inset_frac))))
    if W > 4 * inset and H > 4 * inset:
        warp = warp[inset:H - inset, inset:W - inset]
    return warp


def is_blank(bgr: np.ndarray) -> bool:
    """True when the scan is essentially a uniform (empty) page."""
    gray = cv2.cvtColor(bgr, cv2.COLOR_BGR2GRAY)
    return float(np.std(gray)) < 2.5
