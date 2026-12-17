package sui_rpc

import sui "onaz:chain/sui/core"

OWNER_HEX :: "0xa6f5a7953a75dc632e696cabe60560522a017bf2fb0bd930d1ec22c06f1ee4e4"
OBJECT_ID_HEX :: "0x53e4567ccafa5f36ce84c80aa8bc9be64e0d5ae796884274aef3005ae6733809"
OBJECT_OWNER_HEX :: "0xc8ec1d5b84dd6289e193b9f88de4a994358c9f856135236c3e75a925e1c77ac3"
MULTI_OBJECT_ID_HEX :: "0x77b3482580ee8d5bdc5b824808df54bfec4fc817622e5add0e48f749f01def98"
SECOND_OBJECT_ID_HEX :: "0x9060d87664c26a3f9a509228c21b16dc6797cf787c839a07edc03e6338421091"
TEST_MNEMONIC :: "film crazy soon outside stand loop subway crumble thrive popular green nuclear struggle pistol arm wife phrase warfare march wheat nephew ask sunny firm"
TEST_KP_OWNER_HEX :: "0xa2d14fad60c56049ecf75246a481934691214ce413e6a8ae2fe6834c173a6133"
DIGEST_B58 :: "Gx7V6EteEAqSsptc1kbi1nUEMP7mhr4qV2cYS7JjzbBd"

BALANCE_JSON :: `{"coinType":"0x2::sui::SUI","coinObjectCount":15,"totalBalance":"3000000000","lockedBalance":{},"fundsInAddressBalance":"42"}`
ALL_BALANCES_JSON :: `[{"coinType":"0x2::sui::SUI","coinObjectCount":15,"totalBalance":"3000000000","lockedBalance":{},"fundsInAddressBalance":"42"}]`

COINS_PAGE_JSON :: `{"data":[{"coinType":"0x2::sui::SUI","coinObjectId":"0xd62ca040aba24f862a763851c54908cd2a0ee7d709c11b93d4a2083747b76856","version":"103626","digest":"C9fdokK19BpDCgUgWsJv3cfd4LDyk7WGYBeGhFHbEL2Z","balance":"200000000","previousTransaction":"tw5DzJTfdxTn4f3rekFrhN7dQTUezBgsEhycDobTBLb"},{"coinType":"0x2::sui::SUI","coinObjectId":"0xf44d295a385dc3544d211411b865e8bc4f01f49186970c7cf61e1cc829cc0be7","version":"103626","digest":"5qZkmtN5J5uGHURtiy9BtBhnXATPR2Wa6BJBDLrMzCaf","balance":"200000000","previousTransaction":"AfgFe7ZfjJ5dWV6VAy2LbtvBFhcABkvdvwEjLrRcFqtr"},{"coinType":"0x2::sui::SUI","coinObjectId":"0x42ef9314ccc792dd4401a88e69c66b4c5e43f21e9e57f4abe3c702649d3a7dd0","version":"103626","digest":"FLE2nB2Wio3oUyTx6HyzkrMsWiZxDg9Kk8s7ivvuoBbD","balance":"200000000","previousTransaction":"9er6jxigfuQEKsn9gtPV2oW1zGQRcFtKNijHVe88GUJD"}],"nextCursor":"abcd","hasNextPage":true}`

COINS_PAGE2_JSON :: `{"data":[{"coinType":"0x2::sui::SUI","coinObjectId":"0xd62ca040aba24f862a763851c54908cd2a0ee7d709c11b93d4a2083747b76856","version":"103626","digest":"C9fdokK19BpDCgUgWsJv3cfd4LDyk7WGYBeGhFHbEL2Z","balance":"200000000","previousTransaction":"tw5DzJTfdxTn4f3rekFrhN7dQTUezBgsEhycDobTBLb"}],"nextCursor":null,"hasNextPage":false}`

OBJECT_JSON :: `{"data":{"objectId":"0x53e4567ccafa5f36ce84c80aa8bc9be64e0d5ae796884274aef3005ae6733809","version":"1","digest":"33K5ZXJ3RyubvYaHuEnQ1QXmmbhgtrFwp199dnEbL4n7","type":"0x2::coin::Coin<0x2::sui::SUI>","owner":{"AddressOwner":"0xc8ec1d5b84dd6289e193b9f88de4a994358c9f856135236c3e75a925e1c77ac3"},"previousTransaction":"5PLgmQye6rraDYqpV3npV6H1cUXoJZgJh1dPCyRa3WCv","storageRebate":"100","content":{"dataType":"moveObject","type":"0x2::coin::Coin<0x2::sui::SUI>","hasPublicTransfer":true,"fields":{"balance":"100000000","id":{"id":"0x53e4567ccafa5f36ce84c80aa8bc9be64e0d5ae796884274aef3005ae6733809"}}}}}`

MISSING_OBJECT_JSON :: `{"data":null,"error":{"code":"notExists","object_id":"0x53e4567ccafa5f36ce84c80aa8bc9be64e0d5ae796884274aef3005ae6733809"}}`

MULTI_OBJECTS_JSON :: `[{"data":{"objectId":"0x77b3482580ee8d5bdc5b824808df54bfec4fc817622e5add0e48f749f01def98","version":"1","digest":"2QwXW3qzMEZPAyyP9VHtXbC2tp7iomypQc5XnkyPsu5d","type":"0x2::coin::Coin<0x2::sui::SUI>","owner":{"AddressOwner":"0x504d411325e3c7f89d412044fe99007efb0f94f1e64d2e8090c619a39299d87e"},"previousTransaction":"GcjpL3GJBoiqc7RNwfV1R4411dFPYz4hTNyXQchsq6Sa","storageRebate":"100"}},{"data":null,"error":{"code":"notExists","object_id":"0x9060d87664c26a3f9a509228c21b16dc6797cf787c839a07edc03e6338421091"}}]`

DRY_RUN_JSON :: `{"digest":"DNtx7EmGqSywGbnSC1CKoqmBFEXGvApXpRVt6bU855xP","effects":{"messageVersion":"v1","status":{"status":"success"},"executedEpoch":"0","gasUsed":{"computationCost":"100","storageCost":"100","storageRebate":"10","nonRefundableStorageFee":"0"},"transactionDigest":"8UExPV121BEfWkbymSPDYhh23rVNh3MSWtC5juJ9JGMJ"},"balanceChanges":[{"owner":{"AddressOwner":"0x61fbb5b4f342a40bdbf87fe4a946b9e38d18cf8ffc7b0000b975175c7b6a9576"},"coinType":"0x2::sui::SUI","amount":"-1010"}],"events":[]}`

DRY_RUN_FAILURE_JSON :: `{"digest":"DNtx7EmGqSywGbnSC1CKoqmBFEXGvApXpRVt6bU855xP","effects":{"messageVersion":"v1","status":{"status":"failure","error":"InsufficientGas"},"executedEpoch":"0","gasUsed":{"computationCost":"100","storageCost":"100","storageRebate":"10","nonRefundableStorageFee":"0"},"transactionDigest":"8UExPV121BEfWkbymSPDYhh23rVNh3MSWtC5juJ9JGMJ"},"balanceChanges":[],"events":[]}`

EXECUTE_JSON :: `{"digest":"Gx7V6EteEAqSsptc1kbi1nUEMP7mhr4qV2cYS7JjzbBd","effects":{"messageVersion":"v1","status":{"status":"success"},"executedEpoch":"0","gasUsed":{"computationCost":"100","storageCost":"100","storageRebate":"10","nonRefundableStorageFee":"0"},"transactionDigest":"9agZ3azEMgMqxrDVG8P4GddELfWag2HhimEkpjixHhGE"},"balanceChanges":[{"owner":{"AddressOwner":"0x04b497a916b4656609a7fa827a09184d6f47681d3ba74ce0d7a36c64b2b1f887"},"coinType":"0x2::sui::SUI","amount":"-110"}],"events":[]}`

EVENTS_PAGE_JSON :: `{"data":[{"id":{"txDigest":"FFwCMgC7FHBLEwfL9JeSeR2EhMAZMykUPVW1kE3HgTMe","eventSeq":"1"},"packageId":"0xb2fd632992b01aa25900867288b63d6255ff8223c12b0fd985c49d5777a0d65a","transactionModule":"test","sender":"0xcceee09f44d558691334ec0aff47af033f57162a2f33056e2585e2c46863ac02","type":"0x3::test::Test<0x3::test::Test>","parsedJson":"some_value","bcsEncoding":"base64","bcs":""}],"nextCursor":{"txDigest":"FFwCMgC7FHBLEwfL9JeSeR2EhMAZMykUPVW1kE3HgTMe","eventSeq":"1"},"hasNextPage":true}`

EVENTS_PAGE2_JSON :: `{"data":[{"id":{"txDigest":"FUMhRSj76es8MYeaRYeaBnppk56cuEehKwL2CiU82U7B","eventSeq":"1"},"packageId":"0xb2fd632992b01aa25900867288b63d6255ff8223c12b0fd985c49d5777a0d65a","transactionModule":"test","sender":"0x84bd999f9ff7a1804872957fafa528628a24386298faa98850887f64da841b87","type":"0x3::test::Test<0x3::test::Test>","parsedJson":"some_value","bcsEncoding":"base64","bcs":""}],"nextCursor":null,"hasNextPage":false}`

@(private, require_results)
test_addr :: proc(hex: string) -> sui.Address {
	addr, err := sui.address_from_hex(hex)
	assert(err == .None)
	return addr
}
