#!/usr/bin/env python3
"""Deterministic dynamic selection for reviewed route-catalog candidates.

This module implements the evidence-gated selection policy described in
``Plans/TrailMap-Pack-Catalog-Expansion.md``.  It does not generate geometry,
does not infer duplication from geometry, and does not turn an unreviewed
candidate into an approved route.  Approval is always copied from an explicit
input editorial decision; the engine only orders, deduplicates, gates, and
applies explicitly measured stopping constraints.

The public API is ``select_routes(document)``.  The CLI accepts the JSON input
schema documented in ``selection-schema.md`` and writes a deterministic decision
report.  The report's ``publishSchemaV2ApprovalHandoff`` value has exactly the
approval-document shape consumed by ``publish_schema_v2.py`` and contains only
capacity-selected rows whose input editorial state was exactly ``approved``.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import json
import math
import re
import sys
from collections import Counter, defaultdict
from datetime import datetime
from pathlib import Path

SELECTION_SCHEMA_VERSION = 1
ENGINE_NAME = 'data-pipeline/route_catalog/selection.py'
ENGINE_VERSION = 'route-selection-v1'

ROUTE_ID_RE = re.compile(r'^[a-z0-9]+(?:-[a-z0-9]+)*$')
SHA256_RE = re.compile(r'^[0-9a-fA-F]{64}$')
UTC_TIMESTAMP_RE = re.compile(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$')
DATE_RE = re.compile(r'^\d{4}-\d{2}-\d{2}$')

TRIP_TYPES = {'out-and-back', 'loop', 'point-to-point'}
EDITORIAL_STATES = {'approved', 'unreviewed', 'rejected'}
ACCESS_STATUSES = {
    'open', 'permit-required', 'seasonally-restricted', 'closed',
    'prohibited', 'unknown', 'conflicting',
}
GEOMETRY_APPROVALS = {'approved', 'unverified', 'failed'}
REDISTRIBUTION_STATUSES = {'cleared', 'review-required', 'prohibited'}
POPULARITY_KINDS = {'measured-use', 'official-featured', 'outing-demand', 'documented-local'}
MEASUREMENT_SCOPES = {'route', 'trailhead', 'corridor', 'outing', 'region'}
QUALITY_STATUSES = {'pass', 'fail'}
COVERAGE_DIMENSIONS = ('gateway', 'destination', 'corridor')

TIER_MEASURED_USE = 'measured-route-or-trailhead-use'
TIER_OFFICIAL_OR_OUTING = 'official-or-outing-demand'
TIER_LOCAL_DOCUMENTED = 'documented-local-no-comparable-use'
TIER_ORDER = {
    TIER_MEASURED_USE: 0,
    TIER_OFFICIAL_OR_OUTING: 1,
    TIER_LOCAL_DOCUMENTED: 2,
}

STOP_KINDS = {
    'maxApprovedIncrementalPayloadBytes',
    'maxApprovedForQa',
    'maxReviewForQa',
}

TOP_LEVEL_KEYS = {
    'schemaVersion', 'region', 'candidates', 'demandContext', 'networkSupply',
    'stoppingConditions', 'metadata',
}
REGION_KEYS = {'id', 'name', 'metadata'}
CANDIDATE_KEYS = {
    'id', 'name', 'tripType', 'dedupeGroup', 'itinerary', 'editorialReview',
    'itineraryEvidence', 'centerlineEvidence', 'popularityEvidence',
    'accessEvidence', 'coverage', 'quality', 'incrementalPayloadBytes', 'metadata',
}
ITINERARY_KEYS = {'startName', 'endName', 'direction', 'variant'}
EDITORIAL_KEYS = {
    'state', 'reviewer', 'decisionDate', 'reason', 'routeRevision',
    'candidateFingerprint', 'warnings', 'difficulty', 'difficultySource',
    'area', 'areaSource', 'startName', 'endName', 'updatedAt',
}
EVIDENCE_COMMON_KEYS = {'source', 'sourceDate', 'period', 'url', 'notes'}
ITINERARY_EVIDENCE_KEYS = EVIDENCE_COMMON_KEYS | {
    'officialFeatured', 'prominenceRank', 'maintained',
}
CENTERLINE_EVIDENCE_KEYS = EVIDENCE_COMMON_KEYS | {
    'geometryApproval', 'redistributionStatus', 'compatibleCoverage', 'revision',
}
POPULARITY_EVIDENCE_KEYS = EVIDENCE_COMMON_KEYS | {
    'kind', 'measurementScope', 'comparisonKey', 'season', 'normalizedUse',
    'rawCount', 'operatingDays', 'direction', 'samplingLimitations',
}
ACCESS_EVIDENCE_KEYS = EVIDENCE_COMMON_KEYS | {
    'status', 'reviewed', 'restrictionType', 'permitDetails', 'closureDetails',
}
COVERAGE_KEYS = set(COVERAGE_DIMENSIONS) | {'notes'}
QUALITY_KEYS = {'status', 'reason'}
STOP_CONDITION_KEYS = {'id', 'kind', 'limit', 'unit', 'measuredBy', 'measuredAt', 'reason'}

APPROVAL_HANDOFF_KEYS = {
    'id', 'decision', 'routeRevision', 'candidateFingerprint', 'warnings',
    'difficulty', 'difficultySource', 'area', 'areaSource', 'startName',
    'endName', 'updatedAt',
}


class SelectionInputError(ValueError):
    """Fatal schema or immutable-field validation error.

    ``issues`` is a deterministic list of ``{'path', 'message'}`` objects.  A
    structural input error is fatal because silently dropping or repairing an
    immutable identity/evidence field could change an editorial decision.
    """

    def __init__(self, issues):
        self.issues = sorted(issues, key=lambda item: (item['path'], item['message']))
        message = '; '.join(f"{item['path']}: {item['message']}" for item in self.issues)
        super().__init__(message or 'invalid selection input')


def compact_json(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(',', ':'), allow_nan=False)


def canonical_json_bytes(value):
    return (json.dumps(value, ensure_ascii=False, sort_keys=True, indent=2, allow_nan=False) + '\n').encode('utf-8')


def canonical_json_sha256(value):
    return hashlib.sha256(compact_json(value).encode('utf-8')).hexdigest()


def _issue(issues, path, message):
    issues.append({'path': path, 'message': message})


def _type_name(value):
    if value is None:
        return 'null'
    if type(value) is bool:
        return 'boolean'
    if type(value) is int:
        return 'integer'
    if type(value) is float:
        return 'number'
    if isinstance(value, str):
        return 'string'
    if isinstance(value, list):
        return 'array'
    if isinstance(value, dict):
        return 'object'
    return type(value).__name__


def _is_json_value(value):
    if value is None or type(value) is bool or isinstance(value, str):
        return True
    if type(value) in (int, float):
        return math.isfinite(value)
    if isinstance(value, list):
        return all(_is_json_value(item) for item in value)
    if isinstance(value, dict):
        return all(isinstance(key, str) and _is_json_value(item) for key, item in value.items())
    return False


def _nonblank_string(value):
    return isinstance(value, str) and bool(value.strip())


def _valid_date_or_timestamp(value):
    if not isinstance(value, str):
        return False
    try:
        if DATE_RE.fullmatch(value):
            datetime.strptime(value, '%Y-%m-%d')
            return True
        if UTC_TIMESTAMP_RE.fullmatch(value):
            datetime.strptime(value, '%Y-%m-%dT%H:%M:%SZ')
            return True
    except ValueError:
        return False
    return False


def _valid_utc_timestamp(value):
    if not isinstance(value, str) or not UTC_TIMESTAMP_RE.fullmatch(value):
        return False
    try:
        datetime.strptime(value, '%Y-%m-%dT%H:%M:%SZ')
    except ValueError:
        return False
    return True


def _finite_nonnegative_number(value):
    return type(value) in (int, float) and math.isfinite(value) and value >= 0


def _check_keys(value, allowed, path, issues):
    unknown = sorted(set(value) - allowed, key=repr)
    for key in unknown:
        _issue(issues, f'{path}.{key}', 'unsupported field; remove it or extend the selection schema explicitly')


def _validate_common_evidence(value, path, issues, *, required=True, require_period=False):
    if value is None:
        if required:
            _issue(issues, path, 'evidence object is required')
        return
    if not isinstance(value, dict):
        _issue(issues, path, f'must be an object, got {_type_name(value)}')
        return
    if not _nonblank_string(value.get('source')):
        _issue(issues, f'{path}.source', 'must be nonblank text identifying the evidence source')
    if not _valid_date_or_timestamp(value.get('sourceDate')):
        _issue(issues, f'{path}.sourceDate', 'must be an ISO date or UTC timestamp')
    if require_period and not _nonblank_string(value.get('period')):
        _issue(issues, f'{path}.period', 'must describe the evidence measurement or applicability period')
    if value.get('period') is not None and not _nonblank_string(value.get('period')):
        _issue(issues, f'{path}.period', 'must be nonblank text when present')
    for key in ('url', 'notes'):
        if value.get(key) is not None and not isinstance(value.get(key), str):
            _issue(issues, f'{path}.{key}', f'must be text when present, got {_type_name(value.get(key))}')


def _validate_itinerary(candidate, path, issues):
    value = candidate.get('itinerary')
    if not isinstance(value, dict):
        _issue(issues, path, f'must be an object, got {_type_name(value)}')
        return
    _check_keys(value, ITINERARY_KEYS, path, issues)
    for key in ('startName', 'endName', 'direction', 'variant'):
        if not _nonblank_string(value.get(key)):
            _issue(issues, f'{path}.{key}', 'must be nonblank text so the intended outing is explicit')


def _validate_editorial(candidate, path, issues):
    value = candidate.get('editorialReview')
    if not isinstance(value, dict):
        _issue(issues, path, f'must be an object, got {_type_name(value)}')
        return
    _check_keys(value, EDITORIAL_KEYS, path, issues)
    state = value.get('state')
    if state not in EDITORIAL_STATES:
        _issue(issues, f'{path}.state', f'must be one of {sorted(EDITORIAL_STATES)}')
    if state == 'approved':
        for key in ('reviewer', 'decisionDate', 'reason'):
            if key == 'decisionDate':
                if not _valid_date_or_timestamp(value.get(key)):
                    _issue(issues, f'{path}.{key}', 'approved rows require an ISO decision date or UTC timestamp')
            elif not _nonblank_string(value.get(key)):
                _issue(issues, f'{path}.{key}', 'approved rows require explicit nonblank editorial provenance')
    if value.get('routeRevision') is not None and (type(value.get('routeRevision')) is not int or value['routeRevision'] <= 0):
        _issue(issues, f'{path}.routeRevision', 'must be a positive integer when present')
    fingerprint = value.get('candidateFingerprint')
    if fingerprint is not None and not (isinstance(fingerprint, str) and SHA256_RE.fullmatch(fingerprint)):
        _issue(issues, f'{path}.candidateFingerprint', 'must be a hexadecimal SHA-256 string')
    if value.get('warnings') is not None and not isinstance(value.get('warnings'), list):
        _issue(issues, f'{path}.warnings', 'must be an array when present')
    for value_key, source_key in (('difficulty', 'difficultySource'), ('area', 'areaSource')):
        if (value.get(value_key) is None) != (value.get(source_key) is None):
            _issue(issues, f'{path}.{value_key}', f'must be paired with {source_key}')
        elif value.get(value_key) is not None and not (_nonblank_string(value.get(value_key)) and _nonblank_string(value.get(source_key))):
            _issue(issues, f'{path}.{value_key}', f'and {source_key} must both be nonblank text')
    for key in ('startName', 'endName'):
        if value.get(key) is not None and not _nonblank_string(value.get(key)):
            _issue(issues, f'{path}.{key}', 'must be nonblank text when present')
    if value.get('updatedAt') is not None and not _valid_utc_timestamp(value.get('updatedAt')):
        _issue(issues, f'{path}.updatedAt', 'must be a UTC timestamp in YYYY-MM-DDTHH:MM:SSZ form for schema-v2 handoff compatibility')


def _validate_itinerary_evidence(candidate, path, issues):
    value = candidate.get('itineraryEvidence')
    _validate_common_evidence(value, path, issues)
    if not isinstance(value, dict):
        return
    _check_keys(value, ITINERARY_EVIDENCE_KEYS, path, issues)
    for key in ('officialFeatured', 'maintained'):
        if value.get(key) is not None and type(value.get(key)) is not bool:
            _issue(issues, f'{path}.{key}', 'must be boolean when present')
    rank = value.get('prominenceRank')
    if rank is not None and (type(rank) is not int or rank <= 0):
        _issue(issues, f'{path}.prominenceRank', 'must be a positive integer source ordering when present')


def _validate_centerline_evidence(candidate, path, issues):
    value = candidate.get('centerlineEvidence')
    _validate_common_evidence(value, path, issues)
    if not isinstance(value, dict):
        return
    _check_keys(value, CENTERLINE_EVIDENCE_KEYS, path, issues)
    if value.get('geometryApproval') not in GEOMETRY_APPROVALS:
        _issue(issues, f'{path}.geometryApproval', f'must be one of {sorted(GEOMETRY_APPROVALS)}')
    if value.get('redistributionStatus') not in REDISTRIBUTION_STATUSES:
        _issue(issues, f'{path}.redistributionStatus', f'must be one of {sorted(REDISTRIBUTION_STATUSES)}')
    if type(value.get('compatibleCoverage')) is not bool:
        _issue(issues, f'{path}.compatibleCoverage', 'must be an explicit boolean')
    if value.get('revision') is not None and not _nonblank_string(value.get('revision')):
        _issue(issues, f'{path}.revision', 'must be nonblank text when present')


def _validate_popularity_evidence(candidate, path, issues):
    value = candidate.get('popularityEvidence')
    _validate_common_evidence(value, path, issues, required=False, require_period=True)
    if value is None or not isinstance(value, dict):
        return
    _check_keys(value, POPULARITY_EVIDENCE_KEYS, path, issues)
    kind = value.get('kind')
    if kind not in POPULARITY_KINDS:
        _issue(issues, f'{path}.kind', f'must be one of {sorted(POPULARITY_KINDS)}')
    scope = value.get('measurementScope')
    if scope not in MEASUREMENT_SCOPES:
        _issue(issues, f'{path}.measurementScope', f'must be one of {sorted(MEASUREMENT_SCOPES)}')
    normalized = value.get('normalizedUse')
    if normalized is not None and not _finite_nonnegative_number(normalized):
        _issue(issues, f'{path}.normalizedUse', 'must be a finite nonnegative number; missing evidence must remain null/absent')
    raw_count = value.get('rawCount')
    if raw_count is not None and not _finite_nonnegative_number(raw_count):
        _issue(issues, f'{path}.rawCount', 'must be a finite nonnegative number when present')
    if kind == 'measured-use' and scope in {'route', 'trailhead'}:
        if normalized is None:
            _issue(issues, f'{path}.normalizedUse', 'route/trailhead measured use requires an explicit normalized value; zero is not synthesized')
        if not _nonblank_string(value.get('comparisonKey')):
            _issue(issues, f'{path}.comparisonKey', 'measured use requires a comparison cohort key')
        if not _nonblank_string(value.get('season')):
            _issue(issues, f'{path}.season', 'measured use requires a season label')
    for key in ('comparisonKey', 'season', 'direction', 'samplingLimitations'):
        if value.get(key) is not None and not _nonblank_string(value.get(key)):
            _issue(issues, f'{path}.{key}', 'must be nonblank text when present')
    if value.get('operatingDays') is not None and (type(value.get('operatingDays')) is not int or value['operatingDays'] < 0):
        _issue(issues, f'{path}.operatingDays', 'must be a nonnegative integer when present')


def _validate_access_evidence(candidate, path, issues):
    value = candidate.get('accessEvidence')
    _validate_common_evidence(value, path, issues)
    if not isinstance(value, dict):
        return
    _check_keys(value, ACCESS_EVIDENCE_KEYS, path, issues)
    if value.get('status') not in ACCESS_STATUSES:
        _issue(issues, f'{path}.status', f'must be one of {sorted(ACCESS_STATUSES)}')
    if value.get('reviewed') is not None and type(value.get('reviewed')) is not bool:
        _issue(issues, f'{path}.reviewed', 'must be boolean when present')
    for key in ('restrictionType', 'permitDetails', 'closureDetails'):
        if value.get(key) is not None and not isinstance(value.get(key), str):
            _issue(issues, f'{path}.{key}', f'must be text when present, got {_type_name(value.get(key))}')


def _validate_coverage(candidate, path, issues):
    value = candidate.get('coverage')
    if not isinstance(value, dict):
        _issue(issues, path, f'must be an object, got {_type_name(value)}')
        return
    _check_keys(value, COVERAGE_KEYS, path, issues)
    present = False
    for key in COVERAGE_DIMENSIONS:
        item = value.get(key)
        if item is not None and not _nonblank_string(item):
            _issue(issues, f'{path}.{key}', 'must be nonblank text or null')
        present = present or _nonblank_string(item)
    if not present:
        _issue(issues, path, 'at least one explicit gateway, destination, or corridor key is required')
    if value.get('notes') is not None and not isinstance(value.get('notes'), str):
        _issue(issues, f'{path}.notes', 'must be text when present')


def _validate_candidate(candidate, index, issues):
    path = f'candidates[{index}]'
    if not isinstance(candidate, dict):
        _issue(issues, path, f'must be an object, got {_type_name(candidate)}')
        return
    _check_keys(candidate, CANDIDATE_KEYS, path, issues)
    route_id = candidate.get('id')
    if not (isinstance(route_id, str) and ROUTE_ID_RE.fullmatch(route_id)):
        _issue(issues, f'{path}.id', 'must be a stable lowercase hyphenated route ID')
    if not _nonblank_string(candidate.get('name')):
        _issue(issues, f'{path}.name', 'must be nonblank text')
    if candidate.get('tripType') not in TRIP_TYPES:
        _issue(issues, f'{path}.tripType', f'must be one of {sorted(TRIP_TYPES)}')
    if not _nonblank_string(candidate.get('dedupeGroup')):
        _issue(issues, f'{path}.dedupeGroup', 'must be explicit nonblank text; geometry inference is not available in v1')
    payload = candidate.get('incrementalPayloadBytes')
    if payload is not None and (type(payload) is not int or payload < 0):
        _issue(issues, f'{path}.incrementalPayloadBytes', 'must be a nonnegative integer measured outside this engine')

    _validate_itinerary(candidate, f'{path}.itinerary', issues)
    _validate_editorial(candidate, f'{path}.editorialReview', issues)
    _validate_itinerary_evidence(candidate, f'{path}.itineraryEvidence', issues)
    _validate_centerline_evidence(candidate, f'{path}.centerlineEvidence', issues)
    _validate_popularity_evidence(candidate, f'{path}.popularityEvidence', issues)
    _validate_access_evidence(candidate, f'{path}.accessEvidence', issues)
    _validate_coverage(candidate, f'{path}.coverage', issues)

    quality = candidate.get('quality')
    if quality is not None:
        qpath = f'{path}.quality'
        if not isinstance(quality, dict):
            _issue(issues, qpath, f'must be an object, got {_type_name(quality)}')
        else:
            _check_keys(quality, QUALITY_KEYS, qpath, issues)
            if quality.get('status') not in QUALITY_STATUSES:
                _issue(issues, f'{qpath}.status', f'must be one of {sorted(QUALITY_STATUSES)}')
            if quality.get('reason') is not None and not _nonblank_string(quality.get('reason')):
                _issue(issues, f'{qpath}.reason', 'must be nonblank text when present')
    if candidate.get('metadata') is not None and not _is_json_value(candidate.get('metadata')):
        _issue(issues, f'{path}.metadata', 'must contain only finite JSON values')


def _validate_stop_conditions(value, issues):
    if value is None:
        return []
    if not isinstance(value, list):
        _issue(issues, 'stoppingConditions', f'must be an array, got {_type_name(value)}')
        return []
    validated = []
    seen_ids = set()
    for index, condition in enumerate(value):
        path = f'stoppingConditions[{index}]'
        if not isinstance(condition, dict):
            _issue(issues, path, f'must be an object, got {_type_name(condition)}')
            continue
        _check_keys(condition, STOP_CONDITION_KEYS, path, issues)
        kind = condition.get('kind')
        if kind not in STOP_KINDS:
            _issue(issues, f'{path}.kind', f'must be one of {sorted(STOP_KINDS)}')
        if not _nonblank_string(condition.get('id')):
            _issue(issues, f'{path}.id', 'must be nonblank text identifying the measured constraint')
        elif condition['id'] in seen_ids:
            _issue(issues, f'{path}.id', f'duplicate stopping constraint id {condition["id"]!r}')
        else:
            seen_ids.add(condition['id'])
        if type(condition.get('limit')) is not int or condition.get('limit', -1) < 0:
            _issue(issues, f'{path}.limit', 'must be a nonnegative integer explicitly supplied by measurement')
        expected_unit = 'bytes' if kind == 'maxApprovedIncrementalPayloadBytes' else 'routes'
        if condition.get('unit') != expected_unit:
            _issue(issues, f'{path}.unit', f'must be exactly {expected_unit!r} for {kind}')
        if not _nonblank_string(condition.get('measuredBy')):
            _issue(issues, f'{path}.measuredBy', 'must identify the measurement method or owner')
        if not _valid_date_or_timestamp(condition.get('measuredAt')):
            _issue(issues, f'{path}.measuredAt', 'must be an ISO date or UTC timestamp')
        if condition.get('reason') is not None and not _nonblank_string(condition.get('reason')):
            _issue(issues, f'{path}.reason', 'must be nonblank text when present')
        validated.append(copy.deepcopy(condition))
    return sorted(validated, key=lambda item: (item.get('kind', ''), item.get('id', '')))


def validate_selection_document(document):
    """Validate the immutable input contract and return normalized input pieces.

    The function raises :class:`SelectionInputError` with all discovered issues
    when the document is invalid.  It deliberately performs no repair or type
    coercion.
    """
    issues = []
    if not isinstance(document, dict):
        raise SelectionInputError([{'path': '$', 'message': 'root must be an object'}])
    _check_keys(document, TOP_LEVEL_KEYS, '$', issues)
    if type(document.get('schemaVersion')) is not int or document.get('schemaVersion') != SELECTION_SCHEMA_VERSION:
        _issue(issues, 'schemaVersion', f'must be integer {SELECTION_SCHEMA_VERSION}')

    region = document.get('region')
    if not isinstance(region, dict):
        _issue(issues, 'region', f'must be an object, got {_type_name(region)}')
    else:
        _check_keys(region, REGION_KEYS, 'region', issues)
        if not _nonblank_string(region.get('id')):
            _issue(issues, 'region.id', 'must be nonblank text')
        if region.get('name') is not None and not _nonblank_string(region.get('name')):
            _issue(issues, 'region.name', 'must be nonblank text when present')
        if region.get('metadata') is not None and not _is_json_value(region.get('metadata')):
            _issue(issues, 'region.metadata', 'must contain only finite JSON values')

    candidates = document.get('candidates')
    if not isinstance(candidates, list):
        _issue(issues, 'candidates', f'must be an array, got {_type_name(candidates)}')
        candidates = []
    for index, candidate in enumerate(candidates):
        _validate_candidate(candidate, index, issues)

    ids = Counter(candidate.get('id') for candidate in candidates if isinstance(candidate, dict))
    for route_id in sorted(route_id for route_id, count in ids.items() if isinstance(route_id, str) and count > 1):
        _issue(issues, 'candidates', f'duplicate immutable route id {route_id!r}')

    # Editorial state is a property of the deduplicated outing, not a way to
    # keep reversed copies in separate queues.  Conflicting states are fatal
    # because choosing one would mutate the meaning of the explicit input.
    group_states = defaultdict(set)
    for candidate in candidates:
        if isinstance(candidate, dict) and _nonblank_string(candidate.get('dedupeGroup')):
            review = candidate.get('editorialReview')
            if isinstance(review, dict) and review.get('state') in EDITORIAL_STATES:
                group_states[candidate['dedupeGroup']].add(review['state'])
    for group in sorted(group_states):
        if len(group_states[group]) > 1:
            _issue(issues, 'candidates', f'dedupeGroup {group!r} has conflicting editorial states {sorted(group_states[group])}')

    stop_conditions = _validate_stop_conditions(document.get('stoppingConditions'), issues)
    for key in ('demandContext', 'networkSupply', 'metadata'):
        if document.get(key) is not None and not _is_json_value(document.get(key)):
            _issue(issues, key, 'must contain only finite JSON values')

    if issues:
        raise SelectionInputError(issues)
    return {
        'region': copy.deepcopy(region),
        'candidates': copy.deepcopy(candidates),
        'stopConditions': stop_conditions,
        'demandContext': copy.deepcopy(document.get('demandContext')),
        'networkSupply': copy.deepcopy(document.get('networkSupply')),
        'metadata': copy.deepcopy(document.get('metadata')),
    }


def evidence_tier(candidate):
    """Return the categorical evidence tier; never synthesize missing use."""
    popularity = candidate.get('popularityEvidence')
    if isinstance(popularity, dict):
        if (popularity.get('kind') == 'measured-use'
                and popularity.get('measurementScope') in {'route', 'trailhead'}):
            return TIER_MEASURED_USE
        if (popularity.get('kind') in {'official-featured', 'outing-demand'}
                and popularity.get('measurementScope') in {'route', 'trailhead', 'outing'}):
            return TIER_OFFICIAL_OR_OUTING
    itinerary = candidate.get('itineraryEvidence') or {}
    if itinerary.get('officialFeatured') is True or itinerary.get('prominenceRank') is not None:
        return TIER_OFFICIAL_OR_OUTING
    return TIER_LOCAL_DOCUMENTED


def use_comparison_key(candidate):
    popularity = candidate.get('popularityEvidence')
    if not isinstance(popularity, dict):
        return None
    if evidence_tier(candidate) != TIER_MEASURED_USE:
        return None
    return (
        popularity.get('source'),
        popularity.get('season'),
        popularity.get('comparisonKey'),
    )


def normalized_use(candidate):
    popularity = candidate.get('popularityEvidence')
    if evidence_tier(candidate) != TIER_MEASURED_USE or not isinstance(popularity, dict):
        return None
    return popularity.get('normalizedUse')


def _evidence_summary(evidence):
    """Copy one evidence object into the external decision log.

    The log is deliberately outside installable artifacts, so retaining the
    complete dated evidence record (including operating days, direction, and
    sampling limitations when present) is preferable to reducing provenance to
    a score input.  Required source/date/period keys have already been
    validated before this copy is made.
    """
    if evidence is None:
        return None
    return copy.deepcopy(evidence)


def _candidate_evidence_summary(candidate):
    return {
        'itinerary': _evidence_summary(candidate.get('itineraryEvidence')),
        'centerline': _evidence_summary(candidate.get('centerlineEvidence')),
        'popularity': _evidence_summary(candidate.get('popularityEvidence')),
        'access': _evidence_summary(candidate.get('accessEvidence')),
    }


def hard_gate(candidate):
    """Return ``(decision, reason)`` before ranking, or ``(None, None)``.

    The order is part of the v1 contract.  Access legality is evaluated before
    redistribution, geometry, coverage, and quality so prohibited/closed rows
    cannot be ranked merely because their geometry is otherwise acceptable.
    """
    editorial_state = candidate['editorialReview']['state']
    if editorial_state == 'rejected':
        return 'rejected', 'editorial-rejected'

    access = candidate['accessEvidence']
    access_status = access['status']
    if access_status == 'prohibited':
        return 'rejected', 'access-prohibited'
    if access_status == 'closed':
        return 'rejected', 'access-closed'
    if access_status in {'unknown', 'conflicting'}:
        return 'deferred', f'access-{access_status}'
    if access_status in {'permit-required', 'seasonally-restricted'} and access.get('reviewed') is not True:
        return 'deferred', 'access-permit-or-seasonal-review-required'

    centerline = candidate['centerlineEvidence']
    if centerline['redistributionStatus'] == 'prohibited':
        return 'rejected', 'centerline-redistribution-prohibited'
    if centerline['redistributionStatus'] == 'review-required':
        return 'deferred', 'centerline-redistribution-review-required'
    if centerline['geometryApproval'] != 'approved':
        return 'deferred', f"geometry-{centerline['geometryApproval']}"
    if centerline['compatibleCoverage'] is not True:
        return 'deferred', 'compatible-map-coverage-missing'

    quality = candidate.get('quality') or {'status': 'pass'}
    if quality.get('status') == 'fail':
        return 'deferred', 'route-quality-failure'
    return None, None


def _prominence_rank(candidate):
    return (candidate.get('itineraryEvidence') or {}).get('prominenceRank')


def _coverage_uniqueness(candidates):
    counts = {}
    for dimension in COVERAGE_DIMENSIONS:
        counts[dimension] = Counter(
            candidate['coverage'].get(dimension)
            for candidate in candidates
            if _nonblank_string(candidate['coverage'].get(dimension))
        )
    result = {}
    for candidate in candidates:
        result[candidate['id']] = {
            dimension: bool(
                _nonblank_string(candidate['coverage'].get(dimension))
                and counts[dimension][candidate['coverage'][dimension]] == 1
            )
            for dimension in COVERAGE_DIMENSIONS
        }
    return result


def _precedence_edges(candidates):
    """Build measured-use/evidence-tier precedence edges.

    Edges encode only the first two hierarchical criteria.  In particular, a
    measured-use edge exists only inside the exact same source/season/
    comparison-key cohort.  No edge is created across incompatible cohorts.
    """
    ids = [candidate['id'] for candidate in candidates]
    outgoing = {route_id: set() for route_id in ids}
    incoming_count = {route_id: 0 for route_id in ids}
    by_id = {candidate['id']: candidate for candidate in candidates}
    for index, first_id in enumerate(ids):
        for second_id in ids[index + 1:]:
            first = by_id[first_id]
            second = by_id[second_id]
            first_tier = TIER_ORDER[evidence_tier(first)]
            second_tier = TIER_ORDER[evidence_tier(second)]
            before = None
            if first_tier != second_tier:
                before = first_id if first_tier < second_tier else second_id
            elif first_tier == TIER_ORDER[TIER_MEASURED_USE] and use_comparison_key(first) == use_comparison_key(second):
                first_use = normalized_use(first)
                second_use = normalized_use(second)
                if first_use != second_use:
                    before = first_id if first_use > second_use else second_id
            if before is not None:
                after = second_id if before == first_id else first_id
                if after not in outgoing[before]:
                    outgoing[before].add(after)
                    incoming_count[after] += 1
    return outgoing, incoming_count


def _prominence_hierarchy_component(candidate):
    """Return the explicit prominence component when policy permits it.

    Official prominence is a fallback for outings without direct measured use.
    It is intentionally neutral for the measured-use tier, including when two
    measured cohorts are incompatible with one another.
    """
    if evidence_tier(candidate) == TIER_MEASURED_USE:
        return (False, 0)
    prominence = _prominence_rank(candidate)
    return (
        prominence is None,
        prominence if prominence is not None else 0,
    )


def _serialization_key(candidate, uniqueness):
    prominence_missing, prominence_value = _prominence_hierarchy_component(candidate)
    unique = uniqueness[candidate['id']]
    return (
        prominence_missing,
        prominence_value,
        not unique['gateway'],
        not unique['destination'],
        not unique['corridor'],
        candidate['id'],
    )


def _dedupe_serialization_key(candidate):
    prominence_missing, prominence_value = _prominence_hierarchy_component(candidate)
    return (
        prominence_missing,
        prominence_value,
        candidate['id'],
    )


def _topologically_rank(candidates, serialization_key):
    if not candidates:
        return []
    candidates = sorted(candidates, key=lambda item: item['id'])
    outgoing, incoming_count = _precedence_edges(candidates)
    available = sorted(
        (candidate for candidate in candidates if incoming_count[candidate['id']] == 0),
        key=serialization_key,
    )
    by_id = {candidate['id']: candidate for candidate in candidates}
    ordered = []
    emitted = set()
    while available:
        current = available.pop(0)
        if current['id'] in emitted:
            continue
        ordered.append(current)
        emitted.add(current['id'])
        newly_available = []
        for after_id in sorted(outgoing[current['id']]):
            incoming_count[after_id] -= 1
            if incoming_count[after_id] == 0:
                newly_available.append(by_id[after_id])
        if newly_available:
            available.extend(newly_available)
            available.sort(key=serialization_key)
    if len(ordered) != len(candidates):
        # The edge construction should be acyclic by design.  If a future edit
        # violates that invariant, fail loudly instead of emitting a partial or
        # input-order-dependent ranking.
        raise RuntimeError('route ranking precedence graph contains a cycle')
    return ordered


def rank_candidates(candidates):
    """Return canonical candidates in deterministic hierarchical rank order.

    Evidence tier and comparable measured use form a partial order.  A Kahn
    topological traversal preserves those constraints; the remaining
    hierarchical evidence (official prominence where no direct count exists,
    gateway/destination/corridor uniqueness, stable ID) deterministically
    serializes candidates that are otherwise tied or incomparable.  This avoids
    pretending incompatible use measurements are numerically comparable.
    """
    candidates = sorted(candidates, key=lambda item: item['id'])
    uniqueness = _coverage_uniqueness(candidates)
    return _topologically_rank(
        candidates,
        lambda candidate: _serialization_key(candidate, uniqueness),
    )


def _base_queue_row(candidate, rank=None):
    popularity = candidate.get('popularityEvidence')
    return {
        'id': candidate['id'],
        'name': candidate['name'],
        'tripType': candidate['tripType'],
        'dedupeGroup': candidate['dedupeGroup'],
        'rank': rank,
        'itinerary': copy.deepcopy(candidate['itinerary']),
        'evidenceTier': evidence_tier(candidate),
        'normalizedUse': normalized_use(candidate),
        'useComparison': None if normalized_use(candidate) is None else {
            'source': popularity.get('source'),
            'season': popularity.get('season'),
            'comparisonKey': popularity.get('comparisonKey'),
        },
        'officialProminenceRank': _prominence_rank(candidate),
        'coverage': copy.deepcopy(candidate['coverage']),
        'access': {
            'status': candidate['accessEvidence']['status'],
            'reviewed': candidate['accessEvidence'].get('reviewed'),
        },
        'incrementalPayloadBytes': candidate.get('incrementalPayloadBytes'),
    }


def _approval_handoff_row(candidate):
    review = candidate['editorialReview']
    row = {
        'id': candidate['id'],
        'decision': 'approved',
    }
    for key in (
            'routeRevision', 'candidateFingerprint', 'warnings', 'difficulty',
            'difficultySource', 'area', 'areaSource', 'startName', 'endName',
            'updatedAt'):
        if review.get(key) is not None:
            row[key] = copy.deepcopy(review[key])
    # Keep exactly the keys publish_schema_v2.py accepts.  This guard is part
    # of the handoff contract even if the editorial schema grows later.
    return {key: row[key] for key in sorted(row) if key in APPROVAL_HANDOFF_KEYS}


def _deferred_row(candidate, decision, reason, rank=None, duplicate_of=None, constraint=None):
    row = _base_queue_row(candidate, rank)
    row.update({
        'decision': decision,
        'reason': reason,
        'duplicateOf': duplicate_of,
        'constraint': copy.deepcopy(constraint),
    })
    return row


def _review_row(candidate, rank, review_priority):
    row = _base_queue_row(candidate, rank)
    row['reviewPriority'] = review_priority
    row['reviewReason'] = 'eligible-candidate-requires-explicit-editorial-approval'
    return row


def _approved_row(candidate, rank, queue_position):
    row = _base_queue_row(candidate, rank)
    row['approvedQueuePosition'] = queue_position
    row['editorialApproval'] = {
        'state': 'approved',
        'reviewer': candidate['editorialReview'].get('reviewer'),
        'decisionDate': candidate['editorialReview'].get('decisionDate'),
        'reason': candidate['editorialReview'].get('reason'),
    }
    row['publishSchemaV2Approval'] = _approval_handoff_row(candidate)
    return row


def _decision_log_entry(candidate, queue, decision, reason, rank=None, duplicate_of=None):
    return {
        'routeId': candidate['id'],
        'dedupeGroup': candidate['dedupeGroup'],
        'queue': queue,
        'decision': decision,
        'reason': reason,
        'rank': rank,
        'duplicateOf': duplicate_of,
        'evidenceTier': evidence_tier(candidate),
        'accessStatus': candidate['accessEvidence']['status'],
        'geometryApproval': candidate['centerlineEvidence']['geometryApproval'],
        'normalizedUse': normalized_use(candidate),
        'editorialReview': {
            'state': candidate['editorialReview']['state'],
            'reviewer': candidate['editorialReview'].get('reviewer'),
            'decisionDate': candidate['editorialReview'].get('decisionDate'),
            'reason': candidate['editorialReview'].get('reason'),
        },
        'evidence': _candidate_evidence_summary(candidate),
    }


def _constraint_public_copy(condition):
    return copy.deepcopy(condition)


def select_routes(document):
    """Select and order route candidates from a validated JSON-like document.

    Returns a deterministic JSON-compatible decision report.  The function is
    pure: it does not inspect the filesystem, wall clock, environment, or route
    geometry, and it never mutates ``document``.
    """
    normalized = validate_selection_document(document)
    candidates = normalized['candidates']
    stop_conditions = normalized['stopConditions']

    # Candidate and constraint arrays are semantic sets in this contract.  The
    # fingerprint therefore uses their deterministic canonical ordering rather
    # than accidental input ordering, while still covering every input field.
    fingerprint_document = copy.deepcopy(document)
    fingerprint_document['candidates'] = sorted(
        copy.deepcopy(candidates), key=lambda item: item['id'])
    if isinstance(fingerprint_document.get('stoppingConditions'), list):
        fingerprint_document['stoppingConditions'] = sorted(
            copy.deepcopy(fingerprint_document['stoppingConditions']),
            key=lambda item: (item.get('kind', ''), item.get('id', '')))
    input_fingerprint = canonical_json_sha256(fingerprint_document)
    gated = []
    eligible = []
    log_by_id = {}
    for candidate in sorted(candidates, key=lambda item: item['id']):
        decision, reason = hard_gate(candidate)
        if decision is None:
            eligible.append(candidate)
        else:
            gated.append((candidate, decision, reason))
            log_by_id[candidate['id']] = _decision_log_entry(
                candidate, 'deferred', decision, reason, rank=None)

    # Deduplicate only by the explicit immutable group.  Coverage keys and
    # geometry are never used to infer sameness in v1.
    groups = defaultdict(list)
    for candidate in eligible:
        groups[candidate['dedupeGroup']].append(candidate)
    canonical = []
    duplicates = []
    for group in sorted(groups):
        members = sorted(groups[group], key=lambda item: item['id'])
        # Within one explicit duplicate group the copies represent the same
        # outing, so coverage uniqueness is not meaningful.  Evidence tier,
        # comparable use, prominence, and stable ID choose the representative.
        representative = rank_candidates_without_coverage_for_dedupe(members)
        canonical.append(representative)
        for member in members:
            if member['id'] != representative['id']:
                duplicates.append((member, representative))

    ranked = rank_candidates(canonical)
    rank_by_id = {candidate['id']: index + 1 for index, candidate in enumerate(ranked)}

    for duplicate, representative in duplicates:
        log_by_id[duplicate['id']] = _decision_log_entry(
            duplicate, 'deferred', 'deferred', 'duplicate-explicit-dedupe-group',
            rank=None, duplicate_of=representative['id'])

    approved = []
    review = []
    deferred = []
    stopping_events = []
    approved_payload_bytes = 0
    approved_payload_bytes_complete = True
    approved_stopped = False
    approved_stop_constraint = None
    review_stopped = False
    review_stop_constraint = None

    byte_limits = [condition for condition in stop_conditions if condition['kind'] == 'maxApprovedIncrementalPayloadBytes']
    approved_qa_limits = [condition for condition in stop_conditions if condition['kind'] == 'maxApprovedForQa']
    review_qa_limits = [condition for condition in stop_conditions if condition['kind'] == 'maxReviewForQa']

    for candidate in ranked:
        rank = rank_by_id[candidate['id']]
        state = candidate['editorialReview']['state']
        if state == 'approved':
            if approved_stopped:
                reason = 'after-approved-stopping-condition'
                deferred.append(_deferred_row(candidate, 'deferred', reason, rank=rank,
                                              constraint=approved_stop_constraint))
                log_by_id[candidate['id']] = _decision_log_entry(
                    candidate, 'deferred', 'deferred', reason, rank=rank)
                continue

            blocking_reason = None
            blocking_constraint = None
            for condition in approved_qa_limits:
                if len(approved) + 1 > condition['limit']:
                    blocking_reason = 'approved-qa-capacity-would-be-exceeded'
                    blocking_constraint = condition
                    break
            if blocking_reason is None and byte_limits:
                payload = candidate.get('incrementalPayloadBytes')
                if payload is None:
                    blocking_reason = 'approved-incremental-payload-bytes-missing'
                    blocking_constraint = byte_limits[0]
                else:
                    for condition in byte_limits:
                        if approved_payload_bytes + payload > condition['limit']:
                            blocking_reason = 'approved-incremental-payload-byte-limit-would-be-exceeded'
                            blocking_constraint = condition
                            break

            if blocking_reason is not None:
                approved_stopped = True
                approved_stop_constraint = blocking_constraint
                stopping_events.append({
                    'queue': 'approved',
                    'routeId': candidate['id'],
                    'kind': blocking_constraint['kind'],
                    'constraintId': blocking_constraint['id'],
                    'reason': blocking_reason,
                })
                deferred.append(_deferred_row(candidate, 'deferred', blocking_reason, rank=rank,
                                              constraint=blocking_constraint))
                log_by_id[candidate['id']] = _decision_log_entry(
                    candidate, 'deferred', 'deferred', blocking_reason, rank=rank)
                continue

            approved.append(_approved_row(candidate, rank, len(approved) + 1))
            payload = candidate.get('incrementalPayloadBytes')
            if payload is None:
                approved_payload_bytes_complete = False
            else:
                approved_payload_bytes += payload
            log_by_id[candidate['id']] = _decision_log_entry(
                candidate, 'approved', 'approved', 'explicit-editorial-approval-selected', rank=rank)
        elif state == 'unreviewed':
            if review_stopped:
                reason = 'after-review-stopping-condition'
                deferred.append(_deferred_row(candidate, 'deferred', reason, rank=rank,
                                              constraint=review_stop_constraint))
                log_by_id[candidate['id']] = _decision_log_entry(
                    candidate, 'deferred', 'deferred', reason, rank=rank)
                continue
            blocking_reason = None
            blocking_constraint = None
            for condition in review_qa_limits:
                if len(review) + 1 > condition['limit']:
                    blocking_reason = 'review-qa-capacity-would-be-exceeded'
                    blocking_constraint = condition
                    break
            if blocking_reason is not None:
                review_stopped = True
                review_stop_constraint = blocking_constraint
                stopping_events.append({
                    'queue': 'review',
                    'routeId': candidate['id'],
                    'kind': blocking_constraint['kind'],
                    'constraintId': blocking_constraint['id'],
                    'reason': blocking_reason,
                })
                deferred.append(_deferred_row(candidate, 'deferred', blocking_reason, rank=rank,
                                              constraint=blocking_constraint))
                log_by_id[candidate['id']] = _decision_log_entry(
                    candidate, 'deferred', 'deferred', blocking_reason, rank=rank)
                continue
            review.append(_review_row(candidate, rank, len(review) + 1))
            log_by_id[candidate['id']] = _decision_log_entry(
                candidate, 'review', 'review', 'eligible-but-not-explicitly-approved', rank=rank)
        else:
            # Editorial-rejected rows are normally hard-gated above.  This is a
            # defensive invariant, not an implicit approval path.
            reason = 'editorial-rejected'
            deferred.append(_deferred_row(candidate, 'rejected', reason, rank=rank))
            log_by_id[candidate['id']] = _decision_log_entry(
                candidate, 'deferred', 'rejected', reason, rank=rank)

    for candidate, decision, reason in gated:
        deferred.append(_deferred_row(candidate, decision, reason, rank=None))
    for duplicate, representative in duplicates:
        deferred.append(_deferred_row(
            duplicate, 'deferred', 'duplicate-explicit-dedupe-group', rank=None,
            duplicate_of=representative['id']))

    deferred.sort(key=lambda row: (
        row['rank'] is None,
        row['rank'] if row['rank'] is not None else 0,
        row['reason'],
        row['id'],
    ))

    decision_log = [log_by_id[route_id] for route_id in sorted(log_by_id)]
    handoff_rows = [copy.deepcopy(row['publishSchemaV2Approval']) for row in approved]
    hard_gate_reason_counts = dict(sorted(Counter(reason for _candidate, _decision, reason in gated).items()))
    report = {
        'schemaVersion': SELECTION_SCHEMA_VERSION,
        'engine': {
            'name': ENGINE_NAME,
            'version': ENGINE_VERSION,
        },
        'inputFingerprintSha256': input_fingerprint,
        'region': normalized['region'],
        'metadata': normalized['metadata'],
        'regionContext': {
            'demandContext': normalized['demandContext'],
            'networkSupply': normalized['networkSupply'],
            'use': 'reporting context only; no universal cap, quota, or numeric scoring weight is derived from these values',
        },
        'stoppingConditions': [_constraint_public_copy(condition) for condition in stop_conditions],
        'stoppingEvents': stopping_events,
        'counts': {
            'inputCandidates': len(candidates),
            'hardGatedBeforeRanking': len(gated),
            'rejectedBeforeRanking': sum(1 for _candidate, decision, _reason in gated if decision == 'rejected'),
            'deferredBeforeRanking': sum(1 for _candidate, decision, _reason in gated if decision == 'deferred'),
            'hardGateReasons': hard_gate_reason_counts,
            'eligibleBeforeDedupe': len(eligible),
            'duplicateDeferred': len(duplicates),
            'distinctEligibleAfterDedupe': len(canonical),
            'approved': len(approved),
            'review': len(review),
            'deferred': len(deferred),
            'decisionLogEntries': len(decision_log),
            'approvedIncrementalPayloadBytes': approved_payload_bytes if approved_payload_bytes_complete else None,
            'approvedIncrementalPayloadBytesComplete': approved_payload_bytes_complete,
        },
        'includedCatalog': bool(approved),
        'approved': approved,
        'review': review,
        'deferred': deferred,
        'publishSchemaV2ApprovalHandoff': {
            'schemaVersion': 1,
            'routes': handoff_rows,
        },
        'decisionLog': decision_log,
    }
    return report


def rank_candidates_without_coverage_for_dedupe(candidates):
    """Choose one representative inside an explicit duplicate group.

    This helper intentionally omits coverage uniqueness: copies in one
    dedupeGroup are defined as the same outing, so shared/unique coverage among
    distinct outings is meaningless within the group.  It uses the same
    evidence-tier/same-cohort-use partial order as the main ranking and then
    serializes ties with prominence where permitted and stable ID.
    """
    ordered = _topologically_rank(candidates, _dedupe_serialization_key)
    return ordered[0]


def load_selection_document(path):
    try:
        return json.loads(Path(path).read_text(encoding='utf-8'))
    except OSError as exc:
        raise SelectionInputError([{'path': '$input', 'message': f'could not read input: {exc}'}]) from exc
    except ValueError as exc:
        raise SelectionInputError([{'path': '$input', 'message': f'input is not valid JSON: {exc}'}]) from exc


def write_decision_report(path, report):
    Path(path).write_bytes(canonical_json_bytes(report))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('input', type=Path, help='selection input JSON document')
    parser.add_argument('--output', type=Path, help='write deterministic decision report JSON here; defaults to stdout')
    args = parser.parse_args(argv)
    try:
        document = load_selection_document(args.input)
        report = select_routes(document)
    except SelectionInputError as exc:
        print(f'selection input error: {exc}', file=sys.stderr)
        return 2
    payload = canonical_json_bytes(report)
    if args.output is None:
        sys.stdout.buffer.write(payload)
    else:
        if args.output.exists():
            print(f'selection output already exists: {args.output}', file=sys.stderr)
            return 2
        args.output.write_bytes(payload)
    return 0


__all__ = [
    'SelectionInputError', 'select_routes', 'validate_selection_document',
    'rank_candidates', 'evidence_tier', 'load_selection_document',
    'write_decision_report', 'canonical_json_bytes', 'canonical_json_sha256',
    'TIER_MEASURED_USE', 'TIER_OFFICIAL_OR_OUTING', 'TIER_LOCAL_DOCUMENTED',
]


if __name__ == '__main__':
    raise SystemExit(main())
