import assert from "node:assert/strict";
import test from "node:test";
import { buildAtlasMapPosts } from "../../app/_lib/atlas-map.ts";

test("Map V1 preserves public coordinates, maps shop types and deduplicates each Story and Place pair", () => {
  const story = { id: "a", title: "Story", slug: "story", published_at: "2026-01-01", summary: "" };
  const place = { id: "p", name: "Shop", slug: "shop", country_code: "JP", location_precision: "city" as const, place_type: "yatai", stories: [story, story] };
  const result = buildAtlasMapPosts([{ key: "35,139", latitude: 35, longitude: 139, places: [place] }]);
  assert.deepEqual(result, [{ id: "a:p", title: "Story", slug: "story", locationName: "Shop", latitude: 35, longitude: 139, iconType: "yatai" }]);
  assert.equal(buildAtlasMapPosts([{ key: "0,0", latitude: 0, longitude: 0, places: [{ ...place, place_type: "city" }] }])[0].iconType, "restaurant");
  assert.deepEqual(buildAtlasMapPosts([]), []);
});

test("A multi-shop Story keeps a marker for every public featured Place", () => {
  const story = { id: "tour", title: "Three shops", slug: "three-shops", published_at: "2026-12-14", summary: "" };
  const points = [1, 2, 3].map((number) => ({
    key: `35,${139 + number}`,
    latitude: 35,
    longitude: 139 + number,
    places: [{ id: `shop-${number}`, name: `Shop ${number}`, slug: `shop-${number}`, country_code: "JP", location_precision: "exact" as const, place_type: "restaurant", stories: [story, story] }],
  }));
  const result = buildAtlasMapPosts(points);
  assert.equal(result.length, 3);
  assert.equal(new Set(result.map(({ id }) => id)).size, 3);
  assert.deepEqual(result.map(({ locationName }) => locationName), ["Shop 1", "Shop 2", "Shop 3"]);
  assert.ok(result.every(({ slug }) => slug === "three-shops"));
});
