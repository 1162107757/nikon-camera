package cc.huevia.library;

import java.math.BigDecimal;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

public final class OnlinePresetCameraNameChecks {
    private OnlinePresetCameraNameChecks() {}

    public static int run() throws Exception {
        Map<String, Object> row = new HashMap<>(
                Map.of("id", "past-page", "name", "青色负片", "category", "胶片",
                        "fileUrl", "https://example.invalid/fixture.np3", "sha256", "0".repeat(64),
                        "fileFormat", "NP3", "byteLength", BigDecimal.valueOf(378), "cameraName", "Negative Cyan01a"));
        OnlinePreset indexed = OnlinePreset.fromMap(row);
        OnlinePreset cached = OnlinePreset.fromMap(LibraryJson.object(LibraryJson.parse(
                LibraryJson.stringify(indexed.toMap()))));
        row.put("id", "old");
        row.put("name", "历史预设");
        row.remove("cameraName");
        OnlinePreset legacy = OnlinePreset.fromMap(row);
        row.put("cameraName", "invalid\nname");
        if (!OnlinePreset.fromMap(row).cameraName.isEmpty()) throw new AssertionError("Invalid optional alias");

        OnlinePresetSearch search = new OnlinePresetSearch(new OnlinePresetSearch.Source() {
            public OnlinePresetRepository.CatalogResult fetch() {
                return new OnlinePresetRepository.CatalogResult("error", "", List.of(), false);
            }

            public OnlinePresetRepository.CatalogResult cached() {
                return new OnlinePresetRepository.CatalogResult("cached", "", List.of(cached, legacy), true);
            }
        }, () -> 1L);
        OnlinePresetSearch.Snapshot result = search.load(false);
        if (!result.fromCache
                || !result.matching(" ＣＹＡＮ０１ａ ", "胶片").equals(List.of(cached))
                || !result.matching("Negative Cyan", "风景").isEmpty()
                || !result.matching("青色负片", PresetCategories.ALL).equals(List.of(cached))
                || !result.matching("历史", PresetCategories.ALL).equals(List.of(legacy))) {
            throw new AssertionError("Camera name search from the catalog cache");
        }
        return 6;
    }
}
