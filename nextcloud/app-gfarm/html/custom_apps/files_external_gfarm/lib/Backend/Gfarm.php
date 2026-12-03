<?php
declare(strict_types=1);

namespace OCA\Files_external_gfarm\Backend;

use OCA\Files_External\Lib\Auth\Password\Password;
use OCA\Files_External\Lib\DefinitionParameter;
use OCA\Files_External\Lib\LegacyDependencyCheckPolyfill;
use OCA\Files_External\Lib\Backend\Backend;
use OCA\Files_External\Lib\StorageConfig;
use OCP\IL10N;
use OCA\Files_external_gfarm\Auth\AuthMechanismGfarm;

class BackendGfarm extends Backend {

	public function __construct(IL10N $l, Password $legacyAuth) {
		$storage_class = 'OCA\Files_external_gfarm\Storage\Gfarm';
		$this->init($l);
		return $this
			->setIdentifier($this->identifier)
			->addIdentifierAlias($storage_class) // legacy compat
			->setStorageClass($storage_class)
			->setText($this->text)
			->addParameters([
				(new DefinitionParameter('gfarm_dir',
										$l->t('Gfarm directory')))
				->setTooltip($l->t('absolute path in Gfarm without "," or "\\" (e.g. /home/user1)')),

				(new DefinitionParameter('insecureconn', $l->t('Insecure connection')))
				->setType(DefinitionParameter::VALUE_BOOLEAN)
				->setTooltip($l->t('disable secure connection (only if allowed by the administrator)')),

			])
			->addAuthScheme(AuthMechanismGfarm::SCHEME_GFARM_SHARED_KEY)
			->addAuthScheme(AuthMechanismGfarm::SCHEME_GFARM_GSI_MYPROXY)
			->addAuthScheme(AuthMechanismGfarm::SCHEME_GFARM_XOAUTH2_JWTAGENT)
			#TODO ->addAuthScheme(AuthMechanismGfarm::SCHEME_GFARM_GSI_X509_PRIVKEY)
			->setLegacyAuthMechanism($legacyAuth)
		;
	}

	// SEC-2: the storage ID is a hash of the concatenation of the user
	// name and gfarm_dir without separators (Storage\Gfarm::id_init()).
	// An absolute path makes the boundary unambiguous, so that the IDs of
	// different users do not collide (e.g. "user10" + "/d" and
	// "user1" + "0/d").
	// gfarm_dir is passed to gfarm2fs as "-o subdir=<gfarm_dir>", and FUSE
	// splits option strings at ',' (and handles backslash as an escape), so
	// these characters (and control characters) are not allowed;
	// otherwise other FUSE options could be injected.
	public static function is_valid_gfarm_dir($gfarm_dir): bool {
		return is_string($gfarm_dir) && substr($gfarm_dir, 0, 1) === '/'
			&& strpbrk($gfarm_dir, ",\\") === false
			&& preg_match('/[\x00-\x1f\x7f]/', $gfarm_dir) !== 1;
	}

	public static function is_insecureconn($insecureconn): bool {
		return $insecureconn === 1 || $insecureconn === true;
	}

	// SEC-5: plaintext connections (sharedsecret, gsi_auth, sasl_auth)
	// can be allowed only by the administrator.
	public static function insecureconn_allowed(): bool {
		return getenv('GFARM_ALLOW_INSECURE_CONN') === '1';
	}

	// Validation when the storage is saved (StoragesController::validate()).
	// The same checks are done when the storage is used (Storage\Gfarm).
	public function validateStorage(StorageConfig $storage): bool {
		// normalizes boolean parameters (e.g. "true" -> true)
		if (! parent::validateStorage($storage)) {
			return false;
		}
		if (! self::is_valid_gfarm_dir($storage->getBackendOption('gfarm_dir'))) {
			return false;
		}
		if (self::is_insecureconn($storage->getBackendOption('insecureconn'))
			&& ! self::insecureconn_allowed()) {
			return false;
		}
		return true;
	}
}

class Gfarm extends BackendGfarm {

	public const ID = 'gfarm';
	protected $text;

	protected function init(IL10N $l) {
		$this->identifier = self::ID;
		$this->text = $l->t('Gfarm');
	}
}
