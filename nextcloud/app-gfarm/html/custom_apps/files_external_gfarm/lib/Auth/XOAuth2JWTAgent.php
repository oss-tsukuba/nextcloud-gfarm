<?php
declare(strict_types=1);

namespace OCA\Files_external_gfarm\Auth;

use OCA\Files_External\Lib\Auth\AuthMechanism;
use OCA\Files_External\Lib\DefinitionParameter;
use OCA\Files_External\Lib\StorageConfig;
use OCA\Files_External\Service\BackendService;
use OCP\IUser;
use OCP\IL10N;

/**
 * for XOAUTH2 with jwt-agent
 */
class XOAuth2JWTAgent extends AuthMechanismGfarm {
	public function __construct(IL10N $l) {
		$this
			->setIdentifier(self::SCHEME_GFARM_XOAUTH2_JWTAGENT)
			->setScheme(self::SCHEME_GFARM_XOAUTH2_JWTAGENT)
			->setText($l->t('XOAUTH2+jwt-agent'))
			->addParameters(
				[
					(new DefinitionParameter('user', $l->t('Username')))
					->setTooltip($l->t('Username for OpenID provider and jwt-server')),

					(new DefinitionParameter('password', $l->t('Passphrase')))
					->setType(DefinitionParameter::VALUE_PASSWORD)
					->setTooltip($l->t('Passphrase from jwt-server')),

					(new DefinitionParameter('url', $l->t('URL')))
					->setFlag(DefinitionParameter::FLAG_OPTIONAL)
					->setTooltip($l->t('URL of jwt-server (optional; must be one of the URLs allowed by the administrator)')),

					])
			->finish();  // AuthMechanismGfarm

		// Not available (and not shown) unless the administrator allows
		// jwt-server URLs.
		if (count(self::allowed_jwt_server_urls()) === 0) {
			$this->setVisibility(BackendService::VISIBILITY_NONE);
		}
	}

	// The jwt-server URL must be chosen by the administrator, not by users
	// (users could otherwise make the server connect to arbitrary hosts: SSRF).
	// JWT_SERVER_URLS: comma-separated list of allowed jwt-server URLs
	// (e.g. "https://jwt.example.org"). The first one is the default.
	// If it is empty, XOAUTH2+jwt-agent is not available.
	public static function allowed_jwt_server_urls(): array {
		$conf = getenv('JWT_SERVER_URLS');
		$list = array();
		if ($conf === false) {
			return $list;
		}
		foreach (explode(',', $conf) as $u) {
			$u = rtrim(trim($u), '/');
			if ($u !== '') {
				$list[] = $u;
			}
		}
		return $list;
	}

	// Return the jwt-server URL to use, or null if it is not allowed.
	// An empty URL means the default (the first allowed URL).
	public static function resolve_jwt_server_url($url): ?string {
		$list = self::allowed_jwt_server_urls();
		if (count($list) === 0) {
			return null;
		}
		if ($url === null || trim((string)$url) === '') {
			return $list[0];
		}
		$normalized = rtrim(trim((string)$url), '/');
		if (! in_array($normalized, $list, true)) {
			return null;
		}
		return $normalized;
	}

	// Validation when the storage is saved (StoragesController::validate()):
	// reject URLs not allowed by the administrator.
	public function validateStorage(StorageConfig $storage): bool {
		if (! parent::validateStorage($storage)) {
			return false;
		}
		return self::resolve_jwt_server_url($storage->getBackendOption('url')) !== null;
	}

	// StorageModifierTrait
	// public function manipulateStorageConfig(StorageConfig &$storage, IUser $user = null) {
	// 	parent::manipulateStorageConfig($storage, $user);
	//}
}
