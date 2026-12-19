// Window rows that show another row than the one at their position, as an
// overlay can (see nrxvt.api.map_row), so that mouse events and selections
// in them refer to the row that is shown.
#include "../config.h"
#include "rxvt.h"

// Whether win_row is mapped to another row, which must still exist, as the
// mapping is only renewed on the next refresh after a resize or a reset.
bool
rxvt_term::row_mapped (int win_row) const noexcept
{
  return row_map.active
         && win_row == row_map.win
         && IN_RANGE_EXC (row_map.row, top_row, nrow);
}

// The row shown at win_row of the window.
int
rxvt_term::view_row (int win_row) const noexcept
{
  return row_mapped (win_row) ? row_map.row : view_start + win_row;
}

// The row a selection started at win_row marks. A selection started in a
// mapped row stays in that row (see selection_row), one started elsewhere
// stops at its edge.
int
rxvt_term::selection_mark_row (int win_row) noexcept
{
  row_map.pinned = row_mapped (win_row);
  return view_row (win_row);
}

// The row a selection extended to win_row reaches.
int
rxvt_term::selection_row (int win_row) const noexcept
{
  // the pointer's column still applies, as at the edges of the window
  if (row_map.pinned)
    return selection.mark.row;

  if (row_mapped (win_row) && nrow > 1)
    {
      // stop at the window row next to the mapped one, on the side of the
      // mark, the rows in between are not shown
      int side = selection.mark.row < view_start + win_row ? -1 : 1;
      int win = win_row + side;

      if (!IN_RANGE_EXC (win, 0, nrow))
        win = win_row - side;

      return view_start + win;
    }

  return view_start + win_row;
}

// Limits a selection started in a mapped row to that row, after double and
// triple clicks extended it to the words or the logical line around it.
void
rxvt_term::selection_confine (int row) noexcept
{
  if (!row_map.pinned)
    return;

  if (selection.beg.row < row)
    selection.beg.row = row, selection.beg.col = 0;
  if (selection.end.row > row)
    selection.end.row = row, selection.end.col = ncol;

  if (selection.mark.row < row)
    selection.mark.row = row, selection.mark.col = 0;
  else if (selection.mark.row > row)
    selection.mark.row = row, selection.mark.col = ncol - 1;
}
