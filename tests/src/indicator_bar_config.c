TEST_FUNC(indicator_bar_padding_requires_two_nonnegative_integers,
{
    struct indicator_bar_padding padding = {0};
    TEST_CHECK(parse_indicator_bar_padding("0:14", &padding), true);
    TEST_CHECK(padding.top, 0);
    TEST_CHECK(padding.bottom, 14);

    TEST_CHECK(parse_indicator_bar_padding("4", &padding), false);
    TEST_CHECK(parse_indicator_bar_padding(":4", &padding), false);
    TEST_CHECK(parse_indicator_bar_padding("4:", &padding), false);
    TEST_CHECK(parse_indicator_bar_padding("4:-1", &padding), false);
    TEST_CHECK(parse_indicator_bar_padding("4: 5", &padding), false);
    TEST_CHECK(parse_indicator_bar_padding("4:5:6", &padding), false);
    TEST_CHECK(parse_indicator_bar_padding("4:5abc", &padding), false);
    TEST_CHECK(parse_indicator_bar_padding("2147483648:0", &padding), false);
    TEST_CHECK(parse_indicator_bar_padding("4:999999999999999999999999", &padding), false);
});
