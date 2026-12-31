<script setup lang="ts">
import { onMounted, ref } from 'vue';
import { withBase } from 'vitepress';
import { VPButton } from 'vitepress/theme';

// The Pages build writes these next to the update feeds (scripts/generate-update-feeds.mjs): the disk image of the newest stable and beta
// release of the native app (updates/native/downloads.json), and of ImageFlow 1.1 for macOS 13 and 14 (updates/downloads.json).
// Until they load, or without them, the links open the releases on GitHub.
type Download = { version: string; url: string; size: number };
const href = ref('https://github.com/wirhabenzeit/imageflow/releases/latest');
const detail = ref('');
const older = ref('https://github.com/wirhabenzeit/imageflow/releases/tag/v1.1.0');
const olderVersion = ref('1.1');
async function newest(path: string) {
  try {
    const response = await fetch(withBase(path), { cache: 'no-cache' });
    const { stable, beta } = await response.json() as { stable: Download | null; beta: Download | null };
    return stable ? { ...stable, label: 'Version' } : beta ? { ...beta, label: 'Beta' } : undefined;
  } catch { return undefined; }
}
onMounted(() => {
  void newest('/updates/native/downloads.json').then((download) => {
    if (!download) return;
    href.value = download.url;
    detail.value = `${download.label} ${download.version} · ${Math.round(download.size / 1e6)} MB · `;
  });
  void newest('/updates/downloads.json').then((download) => {
    if (!download) return;
    older.value = download.url;
    olderVersion.value = download.version;
  });
});
</script>

<template>
  <div class="download">
    <VPButton tag="a" size="big" theme="brand" text="Download for Mac" :href="href" />
    <p class="download-detail">{{ detail }}macOS 15 or later, Apple silicon</p>
    <p class="download-detail">macOS 13 or 14? <a :href="older">Download ImageFlow {{ olderVersion }}</a></p>
  </div>
</template>
