import importlib.util
import os
from pathlib import Path
import types
import unittest
from unittest.mock import patch

path = Path(__file__).resolve().parents[1] / 'migrations/lambda/dev_storefront_coverage.py'
spec = importlib.util.spec_from_file_location('coverage_change', path)
coverage = importlib.util.module_from_spec(spec)
spec.loader.exec_module(coverage)


class CoverageChangeTest(unittest.TestCase):
    def test_only_maximum_distance_changes(self):
        rule = {'kind':'DISTANCE','currency':'VES','base_fee':2,'included_km':5,'per_extra_km':0.5,'maximum_km':15}
        base = {'pricing_rules':[rule], 'provider':'existing'}
        override = {'other':'kept'}
        result = coverage.without_limit(base, override)
        self.assertEqual(result, {'other':'kept','pricing_rules':[{k:v for k,v in rule.items() if k!='maximum_km'}]})
        self.assertEqual(base['pricing_rules'][0]['maximum_km'],15)

    def test_published_override_wins_and_reapply_is_idempotent(self):
        base = {'pricing_rules':[{'kind':'DISTANCE','base_fee':2,'maximum_km':15}]}
        override = {'pricing_rules':[{'kind':'DISTANCE','base_fee':3,'maximum_km':20}]}
        result = coverage.without_limit(base, override)
        self.assertEqual(result['pricing_rules'][0]['base_fee'],3)
        self.assertEqual(coverage.without_limit(base,result),result)

    def test_non_distance_rules_remain_unchanged(self):
        base = {'pricing_rules':[{'kind':'FIXED','base_fee':2,'maximum_km':15}]}
        self.assertEqual(coverage.without_limit(base,{}),base)

    def test_missing_configuration_is_rejected(self):
        for value in [None,{},'invalid',[]]:
            with self.subTest(value=value), self.assertRaises(ValueError):
                coverage.without_limit({'pricing_rules':value},{})

    def test_plan_hash_is_stable_and_detects_version_changes(self):
        self.assertEqual(coverage.digest([{'version':1,'node':'a'}]),coverage.digest([{'node':'a','version':1}]))
        self.assertNotEqual(coverage.digest([{'version':1}]),coverage.digest([{'version':2}]))

    def test_production_or_other_function_is_rejected_before_sql(self):
        for environment,arn in [('prod',coverage.FUNCTION),('dev','arn:aws:lambda:us-east-1:277352717693:function:other')]:
            with patch.dict(os.environ,{'ENVIRONMENT':environment,'DB_NAME':'mastererp'}),self.assertRaises(ValueError):
                coverage.execute(None,{'mode':'apply'},types.SimpleNamespace(invoked_function_arn=arn))


if __name__ == '__main__':
    unittest.main()
