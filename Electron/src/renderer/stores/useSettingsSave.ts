import { useRef, useState } from 'react';

import type { SettingsPatch } from '../api.js';
import { settingsStore } from './settingsStore.js';

export function useSettingsSave() {
  const writing = useRef(false);
  const [saving, setSaving] = useState(false);
  const [saveError, setSaveError] = useState<string | null>(null);

  async function save(patch: SettingsPatch): Promise<boolean> {
    if (writing.current) return false;
    writing.current = true;
    setSaving(true);
    setSaveError(null);
    try {
      const result = await settingsStore.applyPatch(patch);
      if (result.status !== 'failed') return true;
      setSaveError(result.error?.message ?? '未知设置错误');
    } catch (error) {
      setSaveError(error instanceof Error ? error.message : '未知设置错误');
    } finally {
      writing.current = false;
      setSaving(false);
    }
    return false;
  }

  return { save, saving, saveError };
}
