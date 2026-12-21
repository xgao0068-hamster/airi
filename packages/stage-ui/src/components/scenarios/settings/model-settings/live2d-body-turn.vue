<script setup lang="ts">
import { normalizeYawDeg } from '@proj-airi/stage-ui-live2d/composables/live2d/multi-angle'
import { useL2dBodyTurn } from '@proj-airi/stage-ui-live2d/stores'
import { Button, FieldRange } from '@proj-airi/ui'
import { computed } from 'vue'
import { useI18n } from 'vue-i18n'

import { Section } from '../../../layouts'

const { t } = useI18n()
const { bodyYawDeg, set } = useL2dBodyTurn()

/** The six directions of a multi-angle suite, with the center yaw of each. A button turns the body to that yaw. */
const presets = [
  { yawDeg: 0, labelKey: 'settings.live2d.body-turn.presets.front' },
  { yawDeg: -45, labelKey: 'settings.live2d.body-turn.presets.left-34' },
  { yawDeg: -90, labelKey: 'settings.live2d.body-turn.presets.left-side' },
  { yawDeg: 180, labelKey: 'settings.live2d.body-turn.presets.back' },
  { yawDeg: 90, labelKey: 'settings.live2d.body-turn.presets.right-side' },
  { yawDeg: 45, labelKey: 'settings.live2d.body-turn.presets.right-34' },
] as const

/** The button of the direction that is closest to the slider, so the buttons show where the slider is. */
const activeYawDeg = computed(() => presets.reduce((nearest, preset) => (
  Math.abs(normalizeYawDeg(bodyYawDeg.value - preset.yawDeg)) < Math.abs(normalizeYawDeg(bodyYawDeg.value - nearest.yawDeg))
    ? preset
    : nearest
)).yawDeg)

const yawDeg = computed({
  get: () => bodyYawDeg.value,
  set: value => set(value),
})
</script>

<template>
  <Section
    :title="t('settings.live2d.body-turn.title')"
    icon="i-solar:refresh-circle-bold-duotone"
    :class="[
      'rounded-xl',
      'bg-white/80  dark:bg-black/75',
      'backdrop-blur-lg',
    ]"
    size="sm"
    :expand="true"
  >
    <p :class="['text-xs text-neutral-500 dark:text-neutral-400']">
      {{ t('settings.live2d.body-turn.description') }}
    </p>
    <FieldRange
      v-model="yawDeg"
      as="div"
      :min="-180"
      :max="180"
      :step="1"
      :label="t('settings.live2d.body-turn.angle')"
      :format-value="(value: number) => `${value}°`"
    />
    <div :class="['grid grid-cols-3 gap-2']">
      <Button
        v-for="preset in presets"
        :key="preset.yawDeg"
        size="sm"
        :variant="preset.yawDeg === activeYawDeg ? 'primary' : 'secondary'"
        @click="set(preset.yawDeg)"
      >
        {{ t(preset.labelKey) }}
      </Button>
    </div>
  </Section>
</template>
