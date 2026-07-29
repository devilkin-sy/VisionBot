import { zlib } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import hilog from '@ohos.hilog';

const TAG: string = 'SaucProtocol';
const DOMAIN: number = 0xD001234;

// ==== SAUC WebSocket 二进制协议常量 ====
export class SaucProtocolVersion {
  static readonly V1: number = 0b0001;
}

export class SaucMessageType {
  static readonly CLIENT_FULL_REQUEST: number = 0b0001;
  static readonly CLIENT_AUDIO_ONLY_REQUEST: number = 0b0010;
  static readonly SERVER_FULL_RESPONSE: number = 0b1001;
  static readonly SERVER_ERROR_RESPONSE: number = 0b1111;
}

export class SaucMessageFlags {
  static readonly NO_SEQUENCE: number = 0b0000;
  static readonly POS_SEQUENCE: number = 0b0001;
  static readonly NEG_SEQUENCE: number = 0b0010;
  static readonly NEG_WITH_SEQUENCE: number = 0b0011;
}

export class SaucSerializationType {
  static readonly NO_SERIALIZATION: number = 0b0000;
  static readonly JSON: number = 0b0001;
}

export class SaucCompressionType {
  static readonly NO_COMPRESSION: number = 0b0000;
  static readonly GZIP: number = 0b0001;
}

// ==== gzip 内存 buffer 压缩/解压（windowBits=31 = gzip 格式）====

export async function gzipCompress(input: ArrayBuffer): Promise<ArrayBuffer> {
  const zip = zlib.createZipSync();
  const outSize: number = Math.max(input.byteLength * 2, 64) + 64;
  const output = new ArrayBuffer(outSize);
  const zStream: zlib.ZStream = {
    nextIn: input,
    availableIn: input.byteLength,
    nextOut: output,
    availableOut: output.byteLength
  };
  await zip.deflateInit2(zStream,
    zlib.CompressLevel.COMPRESS_LEVEL_DEFAULT_COMPRESSION,
    zlib.CompressMethod.DEFLATED,
    31,
    zlib.MemLevel.MEM_LEVEL_DEFAULT,
    zlib.CompressStrategy.COMPRESS_STRATEGY_DEFAULT_STRATEGY
  );
  await zip.deflate(zStream, zlib.CompressFlushMode.FINISH);
  const updatedStream: zlib.ZStream = await zip.getZStream();
  const availOut: number = updatedStream.availableOut ?? 0;
  const compressedSize: number = output.byteLength - availOut;
  if (compressedSize <= 0) {
    hilog.error(DOMAIN, TAG, `gzipCompress: compressedSize=${compressedSize}, availableOut=${availOut}`);
    throw new Error('gzip compress failed: zero output');
  }
  return output.slice(0, compressedSize);
}

export async function gzipDecompress(input: ArrayBuffer): Promise<ArrayBuffer> {
  const zip = zlib.createZipSync();
  const outSize: number = 1024 * 256;
  const output = new ArrayBuffer(outSize);
  const zStream: zlib.ZStream = {
    nextIn: input,
    availableIn: input.byteLength,
    nextOut: output,
    availableOut: output.byteLength
  };
  await zip.inflateInit2(zStream, 31);
  await zip.inflate(zStream, zlib.CompressFlushMode.FINISH);
  const updatedStream: zlib.ZStream = await zip.getZStream();
  const availOut: number = updatedStream.availableOut ?? 0;
  const decompressedSize: number = output.byteLength - availOut;
  if (decompressedSize <= 0) {
    hilog.error(DOMAIN, TAG, `gzipDecompress: decompressedSize=${decompressedSize}, availableOut=${availOut}`);
    throw new Error('gzip decompress failed: zero output');
  }
  return output.slice(0, decompressedSize);
}

// ==== 请求 payload 接口 ====
export interface SaucUserConfig {
  uid: string;
}
export interface SaucAudioConfig {
  format: string;
  codec: string;
  rate: number;
  bits: number;
  channel: number;
}
export interface SaucRequestConfig {
  model_name: string;
  enable_itn: boolean;
  enable_punc: boolean;
  enable_ddc: boolean;
  show_utterances: boolean;
  enable_nonstream: boolean;
  result_type: string;
  end_window_size: number;
  force_to_speech_time: number;
}
export interface SaucRequestPayload {
  user: SaucUserConfig;
  audio: SaucAudioConfig;
  request: SaucRequestConfig;
}

// ==== 响应接口 ====
export interface SaucResultItem {
  text?: string;
  definite?: boolean;
}

export interface SaucResponsePayload {
  result: SaucResponseDetail
}

export interface SaucResponseDetail {
  text?: string,
  utterances?: SaucResultItem[]
}

export interface SaucParsedResponse {
  code: number;
  isLast: boolean;
  sequence: number;
  payload: SaucResponsePayload | null;
}

// ==== 帧构建 ====

function buildHeader(messageType: number, flags: number, serialization: number, compression: number): Uint8Array {
  const header = new Uint8Array(4);
  header[0] = ((SaucProtocolVersion.V1 & 0x0f) << 4) | 1;
  header[1] = ((messageType & 0x0f) << 4) | (flags & 0x0f);
  header[2] = ((serialization & 0x0f) << 4) | (compression & 0x0f);
  header[3] = 0x00;
  return header;
}

export async function buildFullClientRequest(seq: number, payload: SaucRequestPayload): Promise<ArrayBuffer> {
  const header = buildHeader(
    SaucMessageType.CLIENT_FULL_REQUEST,
    SaucMessageFlags.POS_SEQUENCE,
    SaucSerializationType.JSON,
    SaucCompressionType.GZIP
  );

  const payloadJson: string = JSON.stringify(payload);
  const encoder: util.TextEncoder = new util.TextEncoder('utf-8');
  const encoded: Uint8Array = encoder.encodeInto(payloadJson);
  const payloadBuffer: ArrayBuffer = encoded.buffer.slice(encoded.byteOffset, encoded.byteOffset + encoded.byteLength);
  const compressed: ArrayBuffer = await gzipCompress(payloadBuffer);

  const totalSize: number = header.byteLength + 4 + 4 + compressed.byteLength;
  const request = new ArrayBuffer(totalSize);
  const view = new DataView(request);
  const u8 = new Uint8Array(request);

  u8.set(header, 0);
  view.setInt32(4, seq, false);
  view.setUint32(8, compressed.byteLength, false);
  u8.set(new Uint8Array(compressed), 12);

  return request;
}

export async function buildAudioOnlyRequest(seq: number, audioData: ArrayBuffer, isLast: boolean): Promise<ArrayBuffer> {
  let flags: number;
  let actualSeq: number;
  if (isLast) {
    flags = SaucMessageFlags.NEG_WITH_SEQUENCE;
    actualSeq = -seq;
  } else {
    flags = SaucMessageFlags.POS_SEQUENCE;
    actualSeq = seq;
  }

  const header = buildHeader(
    SaucMessageType.CLIENT_AUDIO_ONLY_REQUEST,
    flags,
    SaucSerializationType.NO_SERIALIZATION,
    SaucCompressionType.GZIP
  );

  const compressed: ArrayBuffer = await gzipCompress(audioData);

  const totalSize: number = header.byteLength + 4 + 4 + compressed.byteLength;
  const request = new ArrayBuffer(totalSize);
  const view = new DataView(request);
  const u8 = new Uint8Array(request);

  u8.set(header, 0);
  view.setInt32(4, actualSeq, false);
  view.setUint32(8, compressed.byteLength, false);
  u8.set(new Uint8Array(compressed), 12);

  return request;
}

// ==== 响应解析 ====

export async function parseServerResponse(msg: ArrayBuffer): Promise<SaucParsedResponse> {
  const view = new DataView(msg);

  const byte0: number = view.getUint8(0);
  const headerSize: number = (byte0 & 0x0f) * 4;
  const byte1: number = view.getUint8(1);
  const messageType: number = (byte1 >> 4) & 0x0f;
  const flags: number = byte1 & 0x0f;
  const byte2: number = view.getUint8(2);
  const serialization: number = (byte2 >> 4) & 0x0f;
  const compression: number = byte2 & 0x0f;

  let offset: number = headerSize;

  const response: SaucParsedResponse = {
    code: 0,
    isLast: false,
    sequence: 0,
    payload: null
  };

  if ((flags & 0x01) !== 0) {
    response.sequence = view.getInt32(offset, false);
    offset += 4;
  }
  if ((flags & 0x02) !== 0) {
    response.isLast = true;
  }
  if ((flags & 0x04) !== 0) {
    offset += 4;
  }

  if (messageType === SaucMessageType.SERVER_FULL_RESPONSE) {
    const payloadSize: number = view.getUint32(offset, false);
    offset += 4;
  } else if (messageType === SaucMessageType.SERVER_ERROR_RESPONSE) {
    response.code = view.getInt32(offset, false);
    offset += 4;
    const payloadSize: number = view.getUint32(offset, false);
    offset += 4;
  }

  if (offset >= msg.byteLength) {
    return response;
  }

  const payloadData: ArrayBuffer = msg.slice(offset);

  let decompressed: ArrayBuffer;
  if (compression === SaucCompressionType.GZIP) {
    decompressed = await gzipDecompress(payloadData);
  } else {
    decompressed = payloadData;
  }

  if (serialization === SaucSerializationType.JSON) {
    const decoderOptions: util.TextDecoderOptions = { fatal: false, ignoreBOM: true };
    const decodeOptions: util.DecodeToStringOptions = { stream: false };
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', decoderOptions);
    const text: string = decoder.decodeToString(new Uint8Array(decompressed), decodeOptions);
    response.payload = JSON.parse(text) as SaucResponsePayload;
  }

  return response;
}
