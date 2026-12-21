/// Build-time server endpoints. The project intentionally keeps HTTP + ws://
/// for trusted LAN/private-network deployments; traffic is not encrypted.
const String httpBase = String.fromEnvironment(
  'GROUPIM_HTTP_BASE',
  defaultValue: 'http://127.0.0.1:8080',
);
const String wsBase = String.fromEnvironment(
  'GROUPIM_WS_BASE',
  defaultValue: 'ws://127.0.0.1:8080/ws',
);

/// Public lobby ID; private groups use server-generated grp_ IDs.
const String groupPeerId = '__group__';

const int maxUploadBytes = 100 * 1024 * 1024;
