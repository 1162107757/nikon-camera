package cc.huevia.shared;

import cc.huevia.album.PhotoEditStore;
import cc.huevia.library.SharedJson;
import cc.huevia.ncp.PhotoLocalEdits;
import cc.huevia.ncp.PhotoPortrait;
import cc.huevia.ncp.PortraitRetouch;

import java.io.File;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import java.util.function.BooleanSupplier;
import java.util.function.DoubleConsumer;

import static cc.huevia.ncp.PortraitRetouch.Parameter.FILL;
import static cc.huevia.ncp.PortraitRetouch.Parameter.LIGHT_X;
import static cc.huevia.ncp.PortraitRetouch.Parameter.LIGHT_Y;
import static cc.huevia.ncp.PortraitRetouch.Parameter.NATURAL;
import static cc.huevia.ncp.PortraitRetouch.Parameter.TEXTURE;

/** Copies portable parameters only after the user has confirmed a face in every target. */
final class SharedPortraitBatch {
    private static final int MAX_TARGETS = 24;
    private final SharedRuntime runtime;
    private Receipt receipt;

    SharedPortraitBatch(SharedRuntime runtime) {
        this.runtime = runtime;
    }

    Object request(String operation, Map<String, Object> arguments,
                   BooleanSupplier allowed, DoubleConsumer progress) throws IOException {
        String owner = SharedRuntime.text(arguments, "owner", 64);
        runtime.guardOwner(owner);
        PhotoEditStore store = new PhotoEditStore(runtime.root(), owner);
        if (operation.equals("portrait.batchUndo")) return undo(owner, store, arguments, allowed);
        if (!operation.equals("portrait.batchApply")) throw new IOException("未知的人像批量操作。");
        return apply(owner, store, arguments, allowed, progress);
    }

    private Object apply(String owner, PhotoEditStore store, Map<String, Object> args,
                         BooleanSupplier allowed, DoubleConsumer progress) throws IOException {
        boolean tone = option(args, "tone"), skin = option(args, "skin"), light = option(args, "light");
        if (!tone && !skin && !light) throw new IOException("请选择至少一项要同步的精修参数。");
        Object raw = args.get("targets");
        if (!(raw instanceof List)) throw new IOException("请确认要同步的目标人物。");
        List<?> targets = (List<?>) raw;
        if (targets.isEmpty() || targets.size() > MAX_TARGETS) throw new IOException("每次请选择 1–24 张目标照片。");

        check(allowed);
        File source = original(SharedRuntime.text(args, "path", 4096));
        String sourceSha = runtime.sourceIdentity(source.getPath(), true);
        String expectedSource = SharedRuntime.text(args, "sourceSha", 64);
        if (!expectedSource.isEmpty() && !expectedSource.equals(sourceSha)) throw new IOException("来源照片已变化，请重新确认人物。");
        PhotoEditStore.Draft sourceDraft = runtime.reviewView(source.getPath(), owner, SharedJson.encode(SharedRuntime.object(args.get("recipe"))));
        PhotoPortrait style = sourceDraft.localEdits.portrait;
        PhotoPortrait.Face sourceFace = face(style, SharedRuntime.integer(args, "sourceFace", -1));
        if (!sourceFace.enabled) throw new IOException("请在来源照片中选择启用的人物。");

        List<Change> planned = new ArrayList<>();
        List<Object> skips = new ArrayList<>();
        Set<String> seen = new HashSet<>();
        seen.add(sourceSha);
        for (Object item : targets) {
            check(allowed);
            Map<String, Object> target = SharedRuntime.object(item);
            File photo = original(SharedRuntime.text(target, "path", 4096));
            String sha = SharedRuntime.text(target, "sourceSha", 64);
            if (!sha.matches("[0-9a-f]{64}")) throw new IOException("目标照片缺少本次核对的原图身份。");
            runtime.validateSource(photo.getPath(), sha);
            if (!seen.add(sha)) throw new IOException("来源或目标照片包含同一原图，请取消重复选择。");
            PhotoPortrait.Face detection = checkedAnalysis(target);
            PhotoEditStore.Draft previous = store.read(sha);
            PhotoEditStore.Draft base = previous == null ? new PhotoEditStore.Draft(sha, null, "无滤镜", 0, false) : previous;
            PhotoPortrait result;
            try {
                result = merge(base.localEdits.portrait, detection, style, sourceFace, tone, skin, light);
            } catch (Unavailable unavailable) {
                skips.add(SharedRuntime.map("path", photo.getPath(), "message", unavailable.getMessage()));
                progress.accept(.4 * (planned.size() + skips.size()) / targets.size());
                continue;
            }
            if (result.equals(base.localEdits.portrait)) {
                skips.add(SharedRuntime.map("path", photo.getPath(), "message", "所选精修参数已一致。"));
                progress.accept(.4 * (planned.size() + skips.size()) / targets.size());
                continue;
            }
            PhotoEditStore.Draft next = new PhotoEditStore.Draft(sha, base.presetBytes(), base.name, base.strength,
                    base.adjustments, base.geometry, base.border, base.localEdits.withPortrait(result), false);
            planned.add(new Change(photo, sha, previous, next));
            progress.accept(.4 * (planned.size() + skips.size()) / targets.size());
        }
        runtime.validateSource(source.getPath(), sourceSha);
        List<Change> written = new ArrayList<>();
        try {
            for (Change change : planned) {
                check(allowed);
                runtime.validateSource(change.photo.getPath(), change.sha);
                if (!store.replace(change.sha, change.before, change.after)) throw new IOException("目标照片的编辑已变化，请重新确认。");
                written.add(change);
                progress.accept(.4 + .6 * written.size() / planned.size());
            }
            check(allowed);
        } catch (IOException failure) {
            rollback(store, written, failure);
            throw failure;
        }
        String token = "";
        if (!written.isEmpty()) {
            token = UUID.randomUUID().toString();
            receipt = new Receipt(owner, token, written);
        }
        progress.accept(1);
        return SharedRuntime.map("changed", written.size(), "skipped", skips.size(), "skippedTargets", skips, "receipt", token);
    }

    private Object undo(String owner, PhotoEditStore store, Map<String, Object> args,
                        BooleanSupplier allowed) throws IOException {
        Receipt pending = receipt;
        if (pending == null || !pending.owner.equals(owner) || !pending.id.equals(SharedRuntime.text(args, "receipt", 36))) {
            throw new IOException("此撤销记录已失效，请核对目标照片当前设置。");
        }
        while (pending.processed < pending.changes.size()) {
            check(allowed);
            Change change = pending.changes.get(pending.processed);
            if (store.replace(change.sha, change.after, change.before)) pending.restored++;
            pending.processed++;
        }
        receipt = null;
        return SharedRuntime.map("restored", pending.restored, "changed", pending.processed, "keptNewer", pending.processed - pending.restored);
    }

    private PhotoPortrait.Face checkedAnalysis(Map<String, Object> target) throws IOException {
        PhotoLocalEdits analyzed = SharedRetouch.local(SharedRuntime.map("localData", SharedRuntime.text(target, "analysis", 700_000)));
        PhotoPortrait detected = analyzed.portrait;
        if (!analyzed.withPortrait(PhotoPortrait.NONE).isEmpty() || !detected.isNeutral() || detected.globalSkinMask != null
                || detected.skinSmoothing != 0 || !detected.retouch.equals(PortraitRetouch.NONE)
                || !detected.globalTone.equals(PhotoPortrait.Tone.NONE) || !detected.heals().isEmpty() || detected.bodyShape.hasStoredState()) {
            throw new IOException("目标照片的人脸识别数据无效，请重新确认。");
        }
        PhotoPortrait.Face chosen = face(detected, SharedRuntime.integer(target, "face", -1));
        if (!chosen.enabled || !chosen.strokes.isEmpty() || !chosen.settings.equals(PhotoPortrait.Settings.NONE)
                || !chosen.tone.equals(PhotoPortrait.Tone.NONE) || !chosen.retouch.equals(PortraitRetouch.NONE) || chosen.bodySkinMask != null) {
            throw new IOException("请重新识别目标照片中的人物。");
        }
        // Only the freshly detected semantic mask belongs to this target. Never accept a
        // hidden or zero-strength patch, or brush strokes supplied with batch analysis.
        return chosen.withZones(cc.huevia.ncp.PortraitZones.NONE.withHair(chosen.zones.hair));
    }

    static PhotoPortrait merge(PhotoPortrait target, PhotoPortrait.Face detection, PhotoPortrait source,
                               PhotoPortrait.Face reference, boolean tone, boolean skin, boolean light) throws IOException {
        int currentIndex = -1;
        for (int i = 0; i < target.faces().size(); i++) {
            PhotoPortrait.Face previous = target.faces().get(i);
            double dx = (previous.cx - detection.cx) / Math.min(previous.rx, detection.rx);
            double dy = (previous.cy - detection.cy) / Math.min(previous.ry, detection.ry);
            if (Math.hypot(dx, dy) >= .85) continue;
            if (currentIndex >= 0) throw new Unavailable("此人物与已有选区重叠，请在单张照片中确认。");
            currentIndex = i;
        }
        PhotoPortrait.Face existing = currentIndex < 0 ? detection : target.faces().get(currentIndex);
        if (!existing.enabled) throw new Unavailable("该人物的原有选区已关闭，请先在目标照片中启用。");
        PhotoPortrait.Settings value = existing.settings, sample = reference.settings;
        boolean globalSkin = source.globalSkinMask != null;
        int faceSmoothing = Math.max(sample.smoothing, reference.retouch.get(NATURAL) * 30 / 100);
        int globalSmoothing = globalSkin ? Math.max(source.skinSmoothing, source.retouch.get(NATURAL) * 30 / 100) : 0;
        int smoothing = Math.max(faceSmoothing, globalSmoothing);
        int texture = globalSmoothing > faceSmoothing ? source.retouch.get(TEXTURE) : sample.texture;
        PhotoPortrait.Settings settings = new PhotoPortrait.Settings(
                tone ? sample.brightness : value.brightness,
                tone ? sample.warmth : value.warmth,
                tone ? sample.redness : value.redness,
                skin ? smoothing : value.smoothing,
                skin ? texture : value.texture,
                light ? sample.light : value.light,
                light ? sample.shadows : value.shadows);
        PortraitRetouch retouch = existing.retouch;
        if (skin) retouch = retouch.with(TEXTURE, reference.retouch.get(TEXTURE));
        if (light) retouch = retouch.with(FILL, Math.max(reference.retouch.effective(FILL), globalSkin ? source.retouch.effective(FILL) : 0))
                .with(LIGHT_X, reference.retouch.get(LIGHT_X)).with(LIGHT_Y, reference.retouch.get(LIGHT_Y));
        PhotoPortrait.Tone color = existing.tone;
        if (tone) {
            PhotoPortrait.Tone wanted = reference.tone.isNeutral() && globalSkin ? source.globalTone : reference.tone;
            if (!wanted.isNeutral() && !target.globalTone.isNeutral()) throw new Unavailable("此照片应用了全局肤色，请取消勾选肤色后重试。");
            color = new PhotoPortrait.Tone(wanted.presetId, wanted.colorRGB, wanted.amount, wanted.body && existing.bodySkinMask != null);
        }
        PhotoPortrait.Face edited = existing.withSettings(settings).withTone(color).withRetouch(retouch);
        if (existing.equals(edited)) return target;
        if (currentIndex >= 0) return target.withFace(currentIndex, edited);
        if (target.faces().size() >= PhotoPortrait.MAX_FACES) throw new Unavailable("目标照片已达人物选区上限。");
        return target.addFace(edited);
    }

    private File original(String path) throws IOException {
        File photo = runtime.privateFile(path);
        File directory = new File(runtime.root(), "originals").getCanonicalFile();
        if (!photo.toPath().startsWith(directory.toPath()) || !photo.getName().toLowerCase(java.util.Locale.ROOT).matches(".+\\.(jpg|jpeg|png|heic|heif|hif|webp)")) {
            throw new IOException("请选择应用原图库中已经显影或可直接编辑的照片。");
        }
        return photo;
    }

    private static boolean option(Map<String, Object> args, String key) throws IOException {
        if (!(args.get(key) instanceof Boolean)) throw new IOException("请选择要同步的精修参数。");
        return Boolean.TRUE.equals(args.get(key));
    }

    private static PhotoPortrait.Face face(PhotoPortrait portrait, int index) throws IOException {
        if (index < 0 || index >= portrait.faces().size()) throw new IOException("请先确认照片中的人物。");
        return portrait.faces().get(index);
    }

    private static void check(BooleanSupplier allowed) throws InterruptedIOException {
        if (Thread.currentThread().isInterrupted() || !allowed.getAsBoolean()) throw new InterruptedIOException("账号或任务已变化，人像同步已停止。");
    }

    private static void rollback(PhotoEditStore store, List<Change> written, IOException failure) throws IOException {
        int conflicts = 0;
        for (int i = written.size() - 1; i >= 0; i--) {
            Change change = written.get(i);
            try {
                if (!store.replace(change.sha, change.after, change.before)) conflicts++;
            } catch (IOException rollbackFailure) {
                failure.addSuppressed(rollbackFailure);
                conflicts++;
            }
        }
        if (conflicts > 0) throw new IOException("同步已中止，部分照片已有独立的新编辑，请逐张核对。", failure);
    }

    private static final class Unavailable extends IOException {
        Unavailable(String message) { super(message); }
    }

    private static final class Change {
        final File photo;
        final String sha;
        final PhotoEditStore.Draft before, after;
        Change(File photo, String sha, PhotoEditStore.Draft before, PhotoEditStore.Draft after) {
            this.photo = photo;
            this.sha = sha;
            this.before = before;
            this.after = after;
        }
    }

    private static final class Receipt {
        final String owner, id;
        final List<Change> changes;
        int processed, restored;
        Receipt(String owner, String id, List<Change> changes) {
            this.owner = owner;
            this.id = id;
            this.changes = new ArrayList<>(changes);
        }
    }
}
