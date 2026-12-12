#!/usr/bin/env node
/**
 * 会话日志（session.v4.jsonl.zstd）读写助手。
 *
 * DSH 的会话日志是「若干个带 checksum 的 zstd 帧」，第一帧是 header 行，里面记着
 * identity.cwd；DSH 打开时会校验「header 的 cwd 推出的目录」与「文件实际所在目录」
 * 是否一致，不一致直接判 corrupt。所以换路径导入必须把 header 里的 cwd 一起改掉。
 *
 * 用法：
 *   node session-log.mjs cwd  <file> [<file> ...]      # 输出 [{file, id, cwd, preset}] JSON
 *   node session-log.mjs clear-preset <file>           # 测试用：删掉 header 的 agentPreset
 *   node session-log.mjs rewrite <file> <old> <new> [--header-only]
 *                                                      # 就地改写（原子替换），输出 {file, frames, replaced}
 *
 * 帧的切分复刻 DSH 的 scanZstdFrames：按 magic + frame header + block header 结构扫描，
 * 逐帧 zstdDecompressSync / zstdCompressSync（checksumFlag=1），帧数与帧角色保持不变。
 */
import { chmodSync, readFileSync, renameSync, statSync, unlinkSync, writeFileSync } from 'node:fs'
import { constants, zstdCompressSync, zstdDecompressSync } from 'node:zlib'

const ZSTD_MAGIC = 0xfd2fb528
const CHECKSUM = { params: { [constants.ZSTD_c_checksumFlag]: 1 } }

function scanFrames(buffer) {
  const frames = []
  let offset = 0
  while (offset < buffer.length) {
    const start = offset
    if (buffer.length - offset < 4) throw new Error(`torn frame header at byte ${start}`)
    if (buffer.readUInt32LE(offset) !== ZSTD_MAGIC) throw new Error(`invalid zstd magic at byte ${offset}`)
    offset += 4
    if (offset === buffer.length) throw new Error(`torn frame header at byte ${start}`)
    const descriptor = buffer.readUInt8(offset)
    offset += 1
    if ((descriptor & 24) !== 0) throw new Error(`reserved frame-header bit at byte ${offset - 1}`)
    const contentSizeFlag = descriptor >>> 6
    const singleSegment = (descriptor & 32) !== 0
    const checksum = (descriptor & 4) !== 0
    const dictionaryFlag = descriptor & 3
    const dictionaryBytes = dictionaryFlag === 3 ? 4 : dictionaryFlag
    const contentSizeBytes = contentSizeFlag === 0 ? (singleSegment ? 1 : 0) : 1 << contentSizeFlag
    const rest = (singleSegment ? 0 : 1) + dictionaryBytes + contentSizeBytes
    if (buffer.length - offset < rest) throw new Error(`torn frame header at byte ${start}`)
    offset += rest
    for (;;) {
      if (buffer.length - offset < 3) throw new Error(`torn block header at byte ${start}`)
      const blockHeader = buffer.readUIntLE(offset, 3)
      offset += 3
      const lastBlock = (blockHeader & 1) !== 0
      const blockType = (blockHeader >>> 1) & 3
      const blockSize = blockHeader >>> 3
      if (blockType === 3) throw new Error(`reserved block type at byte ${start}`)
      const payload = blockType === 1 ? 1 : blockSize
      if (buffer.length - offset < payload) throw new Error(`torn block at byte ${start}`)
      offset += payload
      if (lastBlock) break
    }
    if (checksum) {
      if (buffer.length - offset < 4) throw new Error(`torn frame checksum at byte ${start}`)
      offset += 4
    }
    frames.push({ start, end: offset })
  }
  if (frames.length === 0) throw new Error('no zstd frame found')
  return frames
}

function frameText(buffer, frame) {
  return zstdDecompressSync(buffer.subarray(frame.start, frame.end)).toString('utf8')
}

function headerOf(buffer) {
  const frames = scanFrames(buffer)
  const first = frameText(buffer, frames[0])
  const nl = first.indexOf('\n')
  const line = nl === -1 ? first : first.slice(0, nl)
  let parsed
  try {
    parsed = JSON.parse(line)
  } catch {
    throw new Error('header line is not JSON')
  }
  const identity = parsed?.identity ?? parsed
  return {
    id: identity?.id ?? parsed?.id ?? null,
    cwd: identity?.cwd ?? parsed?.cwd ?? null,
    preset: identity?.agentPreset ?? parsed?.agentPreset ?? null,
    frames: frames.length,
  }
}

function cmdCwd(files) {
  const out = []
  for (const file of files) {
    try {
      const buffer = readFileSync(file)
      const h = headerOf(buffer)
      out.push({ file, ok: true, id: h.id, cwd: h.cwd, preset: h.preset, frames: h.frames })
    } catch (error) {
      out.push({ file, ok: false, error: String(error?.message ?? error) })
    }
  }
  process.stdout.write(JSON.stringify(out))
}

function cmdClearPreset(file) {
  const buffer = readFileSync(file)
  const frames = scanFrames(buffer)
  const parts = []
  frames.forEach((frame, index) => {
    let text = frameText(buffer, frame)
    if (index === 0) {
      const nl = text.indexOf('\n')
      const line = nl === -1 ? text : text.slice(0, nl)
      const rest = nl === -1 ? '' : text.slice(nl)
      const header = JSON.parse(line)
      delete header.agentPreset
      text = JSON.stringify(header) + rest
    }
    parts.push(zstdCompressSync(Buffer.from(text, 'utf8'), CHECKSUM))
  })
  const tmp = `${file}.rewrite.${process.pid}`
  const mode = statSync(file).mode & 0o777
  writeFileSync(tmp, Buffer.concat(parts))
  chmodSync(tmp, mode)
  renameSync(tmp, file)
  process.stdout.write(JSON.stringify({ file, preset: headerOf(readFileSync(file)).preset ?? null }))
}

function cmdRewrite(file, oldText, newText, headerOnly) {
  const buffer = readFileSync(file)
  const frames = scanFrames(buffer)
  const parts = []
  let replaced = 0
  frames.forEach((frame, index) => {
    const text = frameText(buffer, frame)
    const next = index === 0 || !headerOnly ? text.split(oldText).join(newText) : text
    if (next !== text) replaced += text.split(oldText).length - 1
    const encoded = Buffer.from(next, 'utf8')
    parts.push(zstdCompressSync(encoded, CHECKSUM))
  })
  const tmp = `${file}.rewrite.${process.pid}`
  const mode = statSync(file).mode & 0o777
  writeFileSync(tmp, Buffer.concat(parts))
  chmodSync(tmp, mode)
  try {
    renameSync(tmp, file)
  } catch (error) {
    try { unlinkSync(tmp) } catch {}
    throw error
  }
  const after = headerOf(readFileSync(file))
  process.stdout.write(JSON.stringify({ file, frames: frames.length, replaced, cwd: after.cwd }))
}

const [cmd, ...rest] = process.argv.slice(2)
if (!cmd) {
  process.stderr.write('usage: session-log.mjs cwd <file...> | rewrite <file> <old> <new> [--header-only]\n')
  process.exit(2)
}
try {
  if (cmd === 'cwd') {
    if (rest.length === 0) throw new Error('cwd 需要至少一个文件')
    cmdCwd(rest)
  } else if (cmd === 'clear-preset') {
    if (rest.length !== 1) throw new Error('clear-preset 需要一个文件')
    cmdClearPreset(rest[0])
  } else if (cmd === 'rewrite') {
    const headerOnly = rest.includes('--header-only')
    const [file, oldText, newText] = rest.filter((x) => x !== '--header-only')
    if (!file || oldText === undefined || newText === undefined) throw new Error('rewrite 需要 file old new')
    cmdRewrite(file, oldText, newText, headerOnly)
  } else {
    throw new Error(`unknown command: ${cmd}`)
  }
} catch (error) {
  process.stderr.write(`[session-log] ${error?.message ?? error}\n`)
  process.exit(1)
}
