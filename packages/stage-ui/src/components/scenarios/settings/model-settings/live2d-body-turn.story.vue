<script setup lang="ts">
import Live2DBodyTurn from './live2d-body-turn.vue'
</script>

<template>
  <Story
    title="Live2D Body Turn"
    group="settings"
    :layout="{ type: 'grid', width: 420 }"
  >
    <Variant
      id="default"
      title="Default"
    >
      <Live2DBodyTurn />
    </Variant>
  </Story>
</template>
