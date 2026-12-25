# Live tests

What the automatic tests cannot see: Quod in real windows of other apps. Go through this list before a release and after changes to capture, the windows or finding papers. Write the date and result into the last table.

## Without a request to a model

`quodcheck --app` captures part of an app's frontmost window and looks for the paper behind it. With `--find` it stops there.

```bash
swift build && .build/debug/quodcheck --app Preview 0.1,0.1,0.8,0.3 --find
```

1. **Finding the paper.** Open the sample page (**Setup Guide…** in Quod's menu) or a paper in each app, and run the command. It should name the paper, count its pages and say `pictures: true`. Apps: Preview, Skim, Safari, Chrome, Firefox, Zotero.
2. **Selecting.** Press the shortcut and look at the frame. Try dragging, holding the space bar, Tab, Escape, and the arrow keys with and without Shift.
3. **Two displays.** Select on the second display. The frame and later the result should appear there.
4. **Light and dark mode.** Open Settings, the setup guide, a result and a plot from **History** in both.
5. **Editing without a model.** Open a check from **History**, change an expression and choose **Check Again**.

## With requests to a model

Each of these makes one to three requests on your plan or API key.

6. **A check by shortcut** of equations (1) and (2) on the sample page, in each app from step 1. The first should be Verified and the second Does Not Hold.
7. **A plot by shortcut** of a formula in one app.
8. **VoiceOver.** With VoiceOver on, copy an equation as text, choose **Check Clipboard**, answer the question about the document in front if there is one, listen for the result, move to a step, open **Exact Expressions**, change one, and choose **Check Again**.

## Results

| Date | Build | What | Result |
|---|---|---|---|
| 2026-12-25 | after `c09449b` | Step 1, sample page in Preview, Safari and Chrome | Found, 1 page, with pictures |
| 2026-12-25 | after `c09449b` | Step 1, sample page in Firefox 162 | No paper, just after Firefox started. Could not be repeated, as its window opened on another Space |
| 2026-12-25 | `9988685` | Step 1, a paper in Zotero | Found, 40 pages, with pictures |
| 2026-12-25 | `9988685` | Step 1, a local PDF in Firefox | No paper in three tries. Firefox does not say which document it shows unless it is asked to (A16) |
| 2026-12-25 | `9988685` | Step 4, setup guide, result and plot in light mode, drawn by the tests and not in the running app | Nothing wrong |
| 2026-12-25 | `e3b12b9` | Step 1 in Firefox: two local PDFs, an arXiv page and an arXiv PDF in several tabs, a second window, right after the start | Found each time, with all pages and pictures |
