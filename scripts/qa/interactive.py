"""Release attestation. An exception never substitutes a PASS for an unobserved check."""

CHECKS = ('finder_copy', 'finder_drag', 'png_paste', 'keyboard_azerty', 'keyboard_qwerty', 'voiceover',
          'light_dark', 'narrow', 'cloud_cancel', 'multi_select', 'escape', 'visible_launch')


def decision(report, evidence, env):
    if report['dirty'] or evidence.get('commit') != report['commit']:
        return 'BLOCKED'
    if all(evidence.get(key) == 'PASS' for key in CHECKS):
        return 'PASS'
    # One publication approved by the maintainer. Never accept a failed check.
    if (env.get('GITHUB_EVENT_NAME') == 'workflow_dispatch'
            and env.get('GITHUB_REPOSITORY') == 'gobelet69/iridecence-pdf-reader'
            and env.get('GITHUB_REF') == 'refs/tags/v3.0.0-beta.3'
            and env.get('GITHUB_SHA') == report['commit']
            and env.get('APP_VERSION') == '3.0.0-beta.3'
            and env.get('REQUIRE_SPARKLE_PUBLIC_KEY') == '1'
            and evidence == dict.fromkeys(CHECKS, 'NOT_OBSERVED') | {
                'commit': report['commit'], 'exception': 'maintainer-approved-beta.3'}):
        return 'WAIVED'
    return 'BLOCKED'
