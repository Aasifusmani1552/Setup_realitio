// SPDX-License-Identifier: SEE LICENSE IN LICENSE
pragma solidity ^0.8.25;

import {AutoAppealableArbitrator} from "../src/AutoAppealableArbitrator.sol";
import {RealitioForeignProxyArbitrum} from "../src/RealitioForeignProxyArbitrum.sol";
import {RealitioHomeProxyArbitrum} from "../src/RealitioHomeProxyArbitrum.sol";
import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
import {IArbitrator} from "@kleros/dispute-resolver-interface-contract-0.8/contracts/IDisputeResolver.sol";
import {IArbitrable} from "@kleros/dispute-resolver-interface-contract-0.8/contracts/IDisputeResolver.sol";
import {IRealitio} from "../src/interfaces/IRealitio.sol";
import {MockBridge} from "./arbitrum/MockBridge.sol";
import {MockInbox} from "./arbitrum/MockInbox.sol";
import {MockOutbox} from "./arbitrum/MockOutbox.sol";
import {MockRealitioHomeProxyArbitrum} from "./arbitrum/MockRealitioHomeProxyArbitrum.sol";
import {MockRealitio} from "./arbitrum/MockRealitio.sol";
import {MockInbox} from "./arbitrum/MockInbox.sol";
import {MockBridge} from "./arbitrum/MockBridge.sol";
import {MockOutbox} from "./arbitrum/MockOutbox.sol";

contract KlerosPoC is Test {
    AutoAppealableArbitrator klerosCourt;
    RealitioForeignProxyArbitrum foreignProxy;
    MockInbox inbox;
    address wNative = makeAddr("WETH like");
    MockRealitioHomeProxyArbitrum homeProxy;
    bytes _arbitratorExtraData = "0x85";
    uint256 winnerMultiplier = 3000;
    uint256 loserMultiplier = 7000;
    uint256 loserAppealPeriodMultiplier = 5000;
    uint256 gasLimit = 1500000;
    uint256 gasPriceBid = 1000000000;
    //Keep in mind that in kleros answers are +1 by answers in realitio
    string questionDescription = "what is kleros?";
    bytes32 questionId = bytes32(0);
    address owner = makeAddr("owner");

    event RulingRelayed(bytes32 _questionID, bytes32 _ruling);
    event AppealDecision(uint256 indexed _disputeID, IArbitrable indexed _arbitrable); //got this from AutoAppealableArbitrator

    function setUp() external {
        console.log("settingUp");
        vm.startPrank(owner);
        MockOutbox outbox = new MockOutbox();
        MockBridge bridge = new MockBridge(address(outbox));
        inbox = new MockInbox(address(bridge), 10000);
        klerosCourt = new AutoAppealableArbitrator(1 ether); //setting arbitration price as 1 ether
        MockRealitio realitio = new MockRealitio();
        homeProxy =
            new MockRealitioHomeProxyArbitrum(IRealitio(address(realitio)), "", address(0), 5, address(inbox), bridge);
        //set l2Sender address as homeProxy in mockOutbox
        outbox.setSender(address(homeProxy));
        //setting up foreignProxy
        foreignProxy = new RealitioForeignProxyArbitrum(
            wNative,
            IArbitrator(klerosCourt),
            _arbitratorExtraData,
            "",
            winnerMultiplier,
            loserMultiplier,
            loserAppealPeriodMultiplier,
            address(homeProxy),
            address(inbox),
            0,
            [gasLimit, gasPriceBid]
        );
        homeProxy.setForeignProxy(address(foreignProxy));
        vm.stopPrank();
        //ask a question, to get a question id
        vm.deal(address(this), 100 ether);
        vm.startPrank(address(this));
        realitio.askQuestion(questionDescription);
        vm.stopPrank();

        //one user give 1 as answer here
        realitio.submitAnswer{value: 0.1 ether}(questionId, bytes32(uint256(1)), 0); //submit initialAnswer with 0.1 eth bond and 0 maxPrevious
        //other user give 2 as answer
        realitio.submitAnswer{value: 0.2 ether}(questionId, bytes32(uint256(2)), 0.1 ether);
        //some other user give 3 as answer here
        realitio.submitAnswer{value: 0.4 ether}(questionId, bytes32(uint256(3)), 0.4 ether);
        //some other user give 4 as answer here
        realitio.submitAnswer{value: 0.8 ether}(questionId, bytes32(uint256(4)), 0.4 ether);
        //check if question created or not
        (,, string memory description,,,) = realitio.questions(0);
        assertEq(keccak256(abi.encodePacked(description)), keccak256(abi.encodePacked(questionDescription)));
        console.log("setup complete");
    }

    function arbitrumGasFee(uint256 _maxSubmissionCost, uint256 _l2GasLimit, uint256 _gasPriceBid)
        private
        view
        returns (uint256 arbitrumFee)
    {
        arbitrumFee = _maxSubmissionCost + 0 + _l2GasLimit * _gasPriceBid; //set l2 value as 0
    }

    function calculateRelayingFee(uint256 ruling, bytes32 _questionID) public returns (uint256) {
        uint256 realitioRuling = ruling != 0 ? ruling - 1 : foreignProxy.REFUSE_TO_ARBITRATE_REALITIO();
        bytes4 methodSelector = RealitioHomeProxyArbitrum.receiveArbitrationAnswer.selector;
        bytes memory data = abi.encodeWithSelector(methodSelector, _questionID, bytes32(realitioRuling));

        uint256 maxSubmissionCost = inbox.calculateRetryableSubmissionFee(data.length, 0); //setting block base fee to 0, this automatically gets the current fee
        uint256 arbitrumFee = arbitrumGasFee(maxSubmissionCost, foreignProxy.l2GasLimit(), foreignProxy.gasPriceBid());
        return arbitrumFee;
    }

    function test_ForeignProxy() external {
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        address thomas = makeAddr("thomas");
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
        vm.deal(thomas, 100 ether);

        //alice requests arbitration
        vm.prank(alice);
        foreignProxy.requestArbitration{value: 2 ether}(questionId, 0.8 ether); //because 1st question id is 0 in mock realitio contract

        //redeem the ticket
        inbox.redeemTicket(0); //because first ticket Id is 0

        //handling arbitration in home proxy
        homeProxy.handleNotifiedRequest(questionId, alice);

        //check if the dispute actually created
        assertEq(foreignProxy.getNumberOfRounds(uint256(questionId)), 1); //1 round should have been created, which means dispute is created

        //Now kleros court gives an appealable ruling, basically it sets the current ruling, and sets the status to appealable
        //kleros court gives 4, i.e. 3rd answer on realitio
        vm.prank(owner);
        klerosCourt.giveAppealableRuling(0, 4, 1 ether, 2 days); //disputeId = 0, because its the first dispute

        //Now users fund appeal to raise dispute again because they believe initial ruling was wrong
        uint256 bobFundingAmount = 1;
        vm.prank(bob);
        //because bob don't have too much eth, bob only funds with 1 wei
        foreignProxy.fundAppeal{value: bobFundingAmount}(uint256(questionId), 3);

        uint256 fundingAmount = 1 ether + (1 ether * (7000 / 10000)); //appealCost + loser multiplier
        vm.prank(alice);
        //alice funds the remaining part to fully fund answer 2
        foreignProxy.fundAppeal{value: fundingAmount}(uint256(questionId), 3); //funding with 1.7 ether (appeal cost + multiplier) full ether because the remaining will be refunded anyways (required amount here is 0.9999 ether)

        vm.prank(thomas);
        vm.expectEmit();
        emit AppealDecision(0, IArbitrable(address(foreignProxy))); //appeal should be created, checking events
        foreignProxy.fundAppeal{value: fundingAmount}(uint256(questionId), 2); //with full 1.7 ether (appeal cost + multiplier)

        //another round is pushed when appeal is created, checking
        assertEq(foreignProxy.getNumberOfRounds(uint256(questionId)), 2);

        /*Now the appeal is raised in kleros court for this disputeId, the final answer will be
        given by the court which should be the final ruling as both the sides got fully funded */

        vm.warp(block.timestamp + 2 days); //appeal period ends in kleros court

        //Now kleros court gives the ruling after voting completes
        vm.prank(owner);
        //simulating the behaviour when the ruling was not in favour of any appealed answers. Jurors chose the right answer 4
        klerosCourt.executeRuling(uint256(questionId)); //court gives final ruling

        uint256 rulingReturnedByKleros = klerosCourt.currentRuling(uint256(questionId)); //this should be 4 because the answer stayed the same

        //confirm if the ruling is correct, as 4 won , so currentRuling should be 4
        assertEq(rulingReturnedByKleros, 4, "Something went wrong");

        uint256 relayFee = calculateRelayingFee(rulingReturnedByKleros, questionId);
        foreignProxy.relayRule{value: relayFee}(questionId, alice); //finally the rule is relayed to home proxy

        //Now users want to withdraw their added ether - the appeal cost
        //Bob added only 1 wei, he try to redeem 1 back
        vm.prank(bob);
        uint256 bobAddedValue = foreignProxy.withdrawFeesAndRewards(uint256(questionId), payable(bob), 0, 3);
        console.log("bob's value recieved: ", bobAddedValue);

        assertEq(bobAddedValue, 0, "bob recieved his added value"); //bob lost his added value, @audit - issue 1, lost full contribution here

        //alice redeems the funds
        vm.prank(alice);
        uint256 aliceAddedValue = foreignProxy.withdrawFeesAndRewards(uint256(questionId), payable(alice), 0, 3);
        console.log("alice's value recieved: ", aliceAddedValue);

        //thomas redeems the funds now
        vm.prank(thomas);
        uint256 thomasAddedValue = foreignProxy.withdrawFeesAndRewards(uint256(questionId), payable(thomas), 0, 2);
        console.log("thomas's value recieved: ", thomasAddedValue);

        //Checking the math here
        //appealCost is 10 ether,  we set explicitly
        uint256 appealCost = 1 ether;

        uint256 calculatedRedeemableValue =
            bobFundingAmount + (fundingAmount - bobFundingAmount) + fundingAmount - appealCost;
        uint256 actuallyRedeemedValue = bobAddedValue + thomasAddedValue + aliceAddedValue;
        console.log("expected redeemable value:", calculatedRedeemableValue);
        console.log("actual redeemable value:", actuallyRedeemedValue);
        assertGt(calculatedRedeemableValue, actuallyRedeemedValue); //@audit - issue 2 confirmed
        console.log("Loss of fund because of rounding:", calculatedRedeemableValue - actuallyRedeemedValue);
    }
}
