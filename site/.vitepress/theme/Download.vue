<script setup lang="ts">
import { onMounted, ref } from 'vue';
import { withBase } from 'vitepress';
import { VPButton } from 'vitepress/theme';

// The Pages build writes updates/downloads.json next to the update feeds (scripts/generate-update-feeds.mjs): the
// disk image of the newest stable and beta release. Until it loads, or without it, the button opens the releases page.
type Download = { version: string; url: string; size: number };
const href = ref('https://github.com/wirhabenzeit/imageflow/releases/latest');
const detail = ref('');
onMounted(async () => {
  try {
    const response = await fetch(withBase('/updates/downloads.json'), { cache: 'no-cache' });
    const downloads = await response.json() as { stable: Download | null; beta: Download | null };
    const download = downloads.stable ?? downloads.beta;
    if (!download) return;
    href.value = download.url;
    detail.value = `${downloads.stable ? 'Version' : 'Beta'} ${download.version} · ${Math.round(download.size / 1e6)} MB · `;
  } catch {}
});
</script>

<template>
  <div class="download">
    <VPButton tag="a" size="big" theme="brand" text="Download for Mac" :href="href" />
    <p class="download-detail">{{ detail }}macOS 13 or later, Apple silicon</p>
  </div>
</template>
