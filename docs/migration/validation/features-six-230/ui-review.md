disposition: fix

## Scope/evidence

Reviewed the six supplied Android-renderer captures (`collage`, `light`, `lens`, each phone 375×812 and tablet 1000×800 at 1.3 text), the changed Flutter UI and its direct lifecycle paths. The images are valid native fixture captures with synthetic source photos; they are not physical-camera evidence. Direction retained: Chinese Operate UI, paper-white home/collage and charcoal editor. No visual comp was requested or approved.

The visible collage layouts, image containment, light controls, frame selection and text fit preserve that direction. Collage is available in the album menu and selection dock; light is in editor More. Lens editing and its labelled 48 dp checkbox are in scrollable metadata/settings lists. Disconnect requires a session-bound confirmation and names what stops and what remains.

Reported validation: 72 Flutter tests, 30 registered Android integration scenarios, 2,003 shared-boundary plus six atmosphere tests, and 32 production USB wire tests. The integration fixture performs full-size collage save and native light/lens exports. These results were supplied by the build thread; this review ran no SDK/build commands.

## Material findings

- **P2 — Android Back is silently blocked during collage work.** `cross-platform/app/lib/photo_collage.dart:524–525` sets `canPop: !busy`, while `loadSelection` (315), `pick` (359) and `save` (435) hold `busy` across file/native render operations. No cancel control exists. In particular, saving renders every source at full resolution before composition, so a slow operation leaves the user unable to leave. This violates the supplied Android system-Back requirement. Preserve operation ownership checks and temporary-file cleanup while allowing cancellation/back; a tiny final import commit may be atomic, but it should not block Back throughout all preparation.

## Fix/recapture list

1. Give busy collage operations a working Back/cancel path, cancel the owned native job, and prevent late UI navigation or an unintended save after cancellation. Verify Back during delayed source preparation and delayed full-size save, plus normal successful saving.
2. After that fix, replace the same six capture files and return for scoring. Keep the current visual identity and 1.3 text coverage.
3. To substantiate visual claims about lens controls, additionally capture the metadata list scrolled to the lens row, with the checkbox both off and on and a long manual value. The current lens captures show the framed result and upper rows; the lower controls being off-screen is an evidence limit, not a demonstrated layout defect.

## Limitations

No physical Nikon/USB session, disconnect/reconnect, shoot-and-transfer, hardware gesture, notification, or performance validation was performed. Raw USB ownership/session correctness is supported by the reported automated checks, not by camera hardware. Integrated iOS build was not tested. Native fixture captures do not prove OS bar/cutout/predictive-Back behavior. Lens controls, error/retry, busy and cancellation states are not visible in the six captures. Existing Windows popup-runner aborts were reported as passing in the Android suite. No web detector ran because this is native UI.
