import { decodeAbiParameters, decodeFunctionData, hexToBigInt, parseAbi, sliceHex, type Hex } from "viem";

const BASE_SEPOLIA = 84532;

const kernel = parseAbi(["function execute(bytes32 mode, bytes executionCalldata)"]);

const allowed = new Set([
	"0x40c10f19",
	"0x095ea7b3",
	"0x2229d0b4",
	"0x00aeef8a",
	"0x00f714ce",
	"0x35e0a856",
	"0xa5841194",
	"0x544b8f79",
	"0x423e045e",
	"0xed4b3f1f",
	"0x07213e6c",
	"0x2c3435cd",
	"0xb1a997ac",
	"0x3fb24782",
	"0xc45930d9",
	"0x6c67bdfa",
	"0x7c1d6f97",
	"0xf3fe12c9",
	"0x4ef88bea",
]);

type Inner = { value: bigint; data: Hex };

function inner(callData: Hex): Inner[] {
	const { args } = decodeFunctionData({ abi: kernel, data: callData });
	const [mode, exec] = args;
	const callType = sliceHex(mode, 0, 1);
	const execType = sliceHex(mode, 1, 2);
	if (execType !== "0x00") throw new Error("exec type");
	if (callType === "0x00") return [{ value: hexToBigInt(sliceHex(exec, 20, 52)), data: sliceHex(exec, 52) }];
	if (callType === "0x01") {
		const [calls] = decodeAbiParameters([{ type: "tuple[]", components: [{ type: "address" }, { type: "uint256" }, { type: "bytes" }] }], exec);
		return calls.map(([, value, data]) => ({ value, data }));
	}
	throw new Error("call type");
}

function sponsor(body: { chainId?: number | string; userOp?: { callData?: Hex } }) {
	if (Number(body.chainId) !== BASE_SEPOLIA || !body.userOp?.callData) return false;
	const calls = inner(body.userOp.callData);
	return calls.length > 0 && calls.every((c) => c.value === 0n && c.data.length >= 10 && allowed.has(c.data.slice(0, 10).toLowerCase()));
}

export default {
	async fetch(req) {
		if (req.method !== "POST") return new Response("colosseo gas policy");
		let proceed = false;
		try {
			proceed = sponsor(await req.json());
		} catch {}
		return Response.json({ proceed, logicalOperator: "or" });
	},
} satisfies ExportedHandler;
