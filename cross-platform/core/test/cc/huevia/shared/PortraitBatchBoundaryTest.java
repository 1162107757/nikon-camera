package cc.huevia.shared;

import cc.huevia.account.AccountRepository;
import cc.huevia.album.PhotoEditStore;
import cc.huevia.library.SharedJson;
import cc.huevia.ncp.PhotoLocalEdits;
import cc.huevia.ncp.PhotoPortrait;
import cc.huevia.ncp.PortraitRetouch;
import cc.huevia.ncp.PortraitZones;
import cc.huevia.ncp.SkinTone;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.stream.Collectors;
import java.util.stream.Stream;

/** User-confirmed face sync must preserve the other people and unrelated draft settings. */
public final class PortraitBatchBoundaryTest {
    private static int checks;

    public static void main(String[] args) throws Exception {
        Path temporary = Files.createTempDirectory("portrait-batch-boundary-");
        try {
            System.out.println("Portrait batch checks: " + run(temporary));
        } finally {
            try (Stream<Path> paths = Files.walk(temporary)) {
                for (Path file : paths.sorted(Comparator.reverseOrder()).collect(Collectors.toList())) Files.deleteIfExists(file);
            }
        }
    }

    public static int run(Path temporary) throws Exception {
        checks = 0;
        Path root = temporary.resolve("portrait-batch");
        SharedRuntime runtime = new SharedRuntime(root.toString(), new EmptyStore(), (method, path, token, body) -> {
            throw new AssertionError("Portrait sync used the network");
        });
        Path originals = Files.createDirectories(root.resolve("originals"));
        Path source = photo(originals, "source.jpg", 1), first = photo(originals, "first.jpg", 2);
        Path second = photo(originals, "second.jpg", 3), conflict = photo(originals, "conflict.jpg", 4);
        PortraitZones.Patch patch = new PortraitZones.Patch(PhotoEditStore.hashFile(source.toFile()),
                .1,.1,.7,.7,1,1,new byte[]{(byte)148,(byte)128,(byte)128});
        PhotoPortrait.Face reference = face(.24).withSettings(new PhotoPortrait.Settings(14, 8, -5, 42, 67, 36, 9))
                .withZones(PortraitZones.NONE.with(0, PortraitZones.Zone.NONE.withValue(3,70,patch)))
                .withTone(SkinTone.custom(0xcbb297, .55, false))
                .withRetouch(PortraitRetouch.NONE.with(PortraitRetouch.Parameter.FILL, 53)
                        .with(PortraitRetouch.Parameter.LIGHT_X, 27)
                        .with(PortraitRetouch.Parameter.TEETH, 77));
        PhotoPortrait.Face other = face(.25).withSettings(new PhotoPortrait.Settings(1, 2, 3, 18, 62, 4, 5));
        PhotoPortrait.Face existing = face(.71).withSettings(new PhotoPortrait.Settings(-5, 9, 1, 22, 56, 12, 2))
                .withRetouch(PortraitRetouch.NONE.with(PortraitRetouch.Parameter.EYE_DETAIL, 19));
        PhotoEditStore.Draft firstBefore = runtime.freezeEdit(first.toString(), "", SharedJson.encode(SharedRuntime.map(
                "geometry", SharedRuntime.map("turns", 1, "mirrored", true), "border", SharedRuntime.map("template", 3),
                "localData", data(PhotoPortrait.NONE.addFace(other).addFace(existing)))));
        PhotoEditStore.Draft conflictBefore = runtime.freezeEdit(conflict.toString(), "", SharedJson.encode(SharedRuntime.map(
                "localData", data(PhotoPortrait.NONE.addFace(face(.66)).withGlobalTone(SkinTone.custom(0xad7859, .7, false))))));
        PhotoPortrait discovered = PhotoPortrait.NONE.addFace(face(.24)).addFace(face(.70));
        Map<String, Object> firstTarget = target(first, discovered, 1);
        Map<String, Object> request = SharedRuntime.map("owner", "", "path", source.toString(),
                "sourceSha", PhotoEditStore.hashFile(source.toFile()), "sourceFace", 0,
                "recipe", SharedRuntime.map("localData", data(PhotoPortrait.NONE.addFace(reference))),
                "targets", List.of(firstTarget, target(second, discovered, 1), target(conflict, discovered, 1)),
                "tone", true, "skin", true, "light", false);
        Map<String, Object> result = call(runtime, "portrait.batchApply", request);
        yes(number(result, "changed") == 2 && number(result, "skipped") == 1);
        yes(((List<?>) result.get("skippedTargets")).size() == 1);
        PhotoEditStore.Draft firstEdited = read(runtime, first);
        PhotoPortrait.Face synced = firstEdited.localEdits.portrait.faces().get(1);
        yes(firstEdited.geometry.equals(firstBefore.geometry) && firstEdited.border.equals(firstBefore.border));
        yes(firstEdited.localEdits.portrait.faces().get(0).equals(other));
        yes(synced.cx == existing.cx && synced.settings.smoothing == 42 && synced.settings.brightness == 14);
        yes(synced.settings.light == 12 && synced.retouch.get(PortraitRetouch.Parameter.EYE_DETAIL) == 19);
        yes(synced.retouch.get(PortraitRetouch.Parameter.TEETH) == 0 && synced.tone.equals(reference.tone));
        yes(!synced.zones.hasStoredState() && !read(runtime,second).localEdits.portrait.hasZones());
        yes(read(runtime, second).localEdits.portrait.faces().size() == 1);
        yes(read(runtime, conflict).identity().equals(conflictBefore.identity()));
        yes(read(runtime, source) == null);
        String receipt = (String) result.get("receipt");
        PhotoEditStore.Draft newer = runtime.freezeEdit(second.toString(), "", SharedJson.encode(SharedRuntime.map("geometry", SharedRuntime.map("turns", 2))));
        Map<String, Object> undo = call(runtime, "portrait.batchUndo", SharedRuntime.map("owner", "", "receipt", receipt));
        yes(number(undo, "restored") == 1 && number(undo, "keptNewer") == 1);
        yes(read(runtime, first).identity().equals(firstBefore.identity()) && read(runtime, second).identity().equals(newer.identity()));
        rejects(() -> call(runtime, "portrait.batchUndo", SharedRuntime.map("owner", "", "receipt", receipt)));

        Map<String, Object> duplicate = new java.util.LinkedHashMap<>(request);
        duplicate.put("targets", List.of(firstTarget, firstTarget));
        rejects(() -> call(runtime, "portrait.batchApply", duplicate));
        Map<String, Object> wrongIdentity = new java.util.LinkedHashMap<>(firstTarget);
        wrongIdentity.put("sourceSha", "0".repeat(64));
        duplicate.put("targets", List.of(wrongIdentity));
        rejects(() -> call(runtime, "portrait.batchApply", duplicate));
        AtomicBoolean cancelled = new AtomicBoolean();
        rejects(() -> runtime.request("portrait.batchApply", SharedJson.encode(request), cancelled::get,
                progress -> { if (progress > .4) cancelled.set(true); }));
        yes(read(runtime, first).identity().equals(firstBefore.identity()) && read(runtime, second).identity().equals(newer.identity()));
        String recipe=SharedJson.encode(request.get("recipe"));
        PhotoEditStore.Draft frozen=runtime.freezeEdit(source.toString(),"",recipe);
        yes(read(runtime,source).localEdits.equals(frozen.localEdits));
        yes(runtime.reviewView(source.toString(),"",recipe).identity().equals(frozen.identity()));
        rejects(() -> runtime.reviewView(first.toString(),"",recipe));
        rejects(() -> runtime.freezeEdit(second.toString(),"",recipe));
        Map<String,Object> bundle=SharedRuntime.object(call(runtime,"recipe.pack",request).get("bundle"));
        yes(!new SharedRecipe(SharedJson.encode(bundle.get("recipe"))).local.portrait.hasZones());
        bundle.put("recipe",request.get("recipe"));
        Map<String,Object> applied=call(runtime,"recipe.unpack",SharedRuntime.map("owner","","path",first.toString(),
                "bundle",bundle,"recipe",SharedRuntime.map()));
        yes(!new SharedRecipe(SharedJson.encode(applied.get("recipe"))).local.portrait.hasZones());
        return checks;
    }

    private static String data(PhotoPortrait portrait) throws IOException {
        return (String) SharedJson.object(SharedRetouch.result(PhotoLocalEdits.NONE.withPortrait(portrait), () -> false)).get("localData");
    }

    private static Map<String, Object> target(Path photo, PhotoPortrait portrait, int index) throws IOException {
        return SharedRuntime.map("path", photo.toString(), "sourceSha", PhotoEditStore.hashFile(photo.toFile()),
                "face", index, "analysis", data(portrait));
    }

    private static PhotoPortrait.Face face(double center) {
        return new PhotoPortrait.Face(center, .4, .11, .15, 0, 185, 139, 117, true,
                PhotoPortrait.Settings.NONE, List.of());
    }

    private static Path photo(Path root, String name, int tag) throws IOException {
        return Files.write(root.resolve(name), new byte[] {(byte) tag, 1, 2, 3});
    }

    private static PhotoEditStore.Draft read(SharedRuntime runtime, Path photo) throws IOException {
        return new PhotoEditStore(runtime.root(), "").read(PhotoEditStore.hashFile(photo.toFile()));
    }

    private static Map<String, Object> call(SharedRuntime runtime, String operation, Map<String, Object> p) throws IOException {
        return SharedJson.object(runtime.request(operation, SharedJson.encode(p)));
    }

    private static int number(Map<String, Object> map, String key) { return ((Number) map.get(key)).intValue(); }

    private static void yes(boolean condition) {
        checks++;
        if (!condition) throw new AssertionError("Portrait batch boundary " + checks);
    }

    private interface Action { void run() throws Exception; }

    private static void rejects(Action action) throws Exception {
        checks++;
        try { action.run(); } catch (IOException expected) { return; }
        throw new AssertionError("Invalid portrait batch accepted");
    }

    private static final class EmptyStore implements AccountRepository.Store {
        public byte[] read() { return null; }
        public void write(byte[] bytes) { }
        public void clear() { }
    }
}
