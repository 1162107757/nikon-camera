import { createHmac } from 'node:crypto';
import { ServiceError } from './cloudbase.mjs';
import { createAbuseContext } from './abuse.mjs';
import { IOS_BUNDLE_IDS } from './ipa.mjs';

const UUID = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
const packages = { android: ['cc.huevia', 'cc.huevia.next'], ios: IOS_BUNDLE_IDS };
export function createAppUsageRoutes({ store, trustedProxyHops = 0, trustedProxyAddresses, trustedForwardedProxyAddresses }) {
  const secret = store.serviceKey || 'local-app-usage-test-key';
  const abuse = createAbuseContext({ store, secret, trustedProxyHops, trustedProxyAddresses, trustedForwardedProxyAddresses });
  const identity = (platform, packageName) => {
    if (!packages[platform]?.includes(packageName)) throw new ServiceError(400, 'USAGE_PACKAGE_INVALID', '应用身份无效。');
  };
  async function rpc(name, body) {
    const result = await store.rpc(name, body);
    if (result?.error) throw new ServiceError(result.error === 'BUDGET' ? 429 : 400, `USAGE_${result.error}`, '使用统计请求未完成，请稍后重试。');
    return result;
  }
  return {
    async publicRoute(req, res, { path, json, readJson }) {
      if (path !== '/app/usage') return false;
      if (req.method !== 'POST') throw new ServiceError(405, 'METHOD_NOT_ALLOWED', '请使用 POST 上报使用状态。');
      const body = await readJson(req, 2048);
      identity(body.platform, body.packageName);
      if (!UUID.test(body.installationId || '') || !UUID.test(body.launchId || '') || !['launch', 'heartbeat', 'state'].includes(body.event)
        || typeof body.loggedIn !== 'boolean' || !Number.isInteger(body.versionCode) || body.versionCode < 1 || body.versionCode > 2147483647
        || typeof body.versionName !== 'string' || !/^[0-9A-Za-z][0-9A-Za-z._+\-]{0,99}$/.test(body.versionName)) {
        throw new ServiceError(400, 'USAGE_INVALID', '使用统计资料无效。');
      }
      const installationHash = createHmac('sha256', secret).update(`app-usage:${body.platform}:${body.packageName}:${body.installationId.toLowerCase()}`).digest('hex');
      const result = await rpc('nikon_app_usage_record', {
        p_installation: installationHash, p_launch: body.launchId.toLowerCase(), p_platform: body.platform,
        p_package: body.packageName, p_version_code: body.versionCode, p_version_name: body.versionName,
        p_logged_in: body.loggedIn, p_event: body.event, p_source: abuse.context(req).sourceHash,
      });
      res.setHeader('Cache-Control', 'no-store'); json(res, result); return true;
    },
    async adminRoute(req, res, { path, url, session, json, readJson }) {
      if (path !== '/api/app-usage' && path !== '/api/app-usage/settings') return false;
      const administrator = session?.username ? await store.findAdmin(session.username) : null;
      if (!administrator || administrator.disabled) throw new ServiceError(403, 'USAGE_FORBIDDEN', '请使用有效的后台管理员账号。');
      if (path === '/api/app-usage' && req.method === 'GET') {
        const platform = url.searchParams.get('platform') || 'android', packageName = url.searchParams.get('packageName') || 'cc.huevia.next';
        identity(platform, packageName);
        const days = Number(url.searchParams.get('days') || '30');
        if (![7, 30, 90].includes(days)) throw new ServiceError(400, 'USAGE_DAYS_INVALID', '请选择 7、30 或 90 天。');
        res.setHeader('Cache-Control', 'no-store');
        json(res, await rpc('nikon_app_usage_summary', { p_platform: platform, p_package: packageName, p_days: days })); return true;
      }
      if (path === '/api/app-usage/settings' && req.method === 'PUT') {
        const body = await readJson(req, 1024);
        if (typeof body.promptProbability !== 'number' || !Number.isFinite(body.promptProbability) || body.promptProbability < 0 || body.promptProbability > 1) {
          throw new ServiceError(400, 'USAGE_PROBABILITY_INVALID', '提醒概率应为 0–100%。');
        }
        json(res, await rpc('nikon_app_usage_settings_update', { p_probability: body.promptProbability, p_actor: session.username })); return true;
      }
      throw new ServiceError(405, 'METHOD_NOT_ALLOWED', '此统计操作不支持该请求方式。');
    },
  };
}
