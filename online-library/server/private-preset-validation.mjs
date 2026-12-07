import { createHash } from 'node:crypto';
import { ValidationError, validatePresetFile } from './validation.mjs';

/** Private storage may retain bounded NP2 records without claiming rendering support. */
export function validatePrivatePresetFile(value) {
  const data = value instanceof Uint8Array ? Buffer.from(value) : null;
  const np2 = data?.length >= 16 && data.subarray(0, 4).equals(Buffer.from([78, 67, 80, 0]))
    && data.readUInt32BE(4) === 0x100 && data.readUInt32BE(8) === 4
    && /^02[0-9]{2}$/.test(data.subarray(12, 16).toString('latin1'));
  if (!np2) return validatePresetFile(value);
  const invalid = message => { throw new ValidationError('invalid_np2', message); };
  if (data.length > 1048576) invalid('NP2 文件超过 1 MiB。');
  const ids = new Set(); let offset = 4;
  while (offset <= data.length - 4) {
    const id = data.readUInt32BE(offset); offset += 4;
    if (id === 0) {
      if (offset !== data.length) invalid('NP2 终止标记后存在附加数据。');
      return { sha256: createHash('sha256').update(data).digest('hex'), byteLength: data.length,
        ncpVersion: data.subarray(12, 16).toString('ascii'), fileFormat: 'NP2', extension: 'np2' };
    }
    if (offset > data.length - 4) invalid('NP2 记录缺少长度。');
    const length = data.readUInt32BE(offset); offset += 4;
    if (length > data.length - offset || ids.has(id) || ids.size >= 256)
      invalid('NP2 记录被截断、重复或过多。');
    ids.add(id); offset += length;
  }
  invalid('NP2 缺少完整的终止标记。');
}
