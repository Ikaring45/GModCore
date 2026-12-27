#include "PADIVP.h"
#include <cstdio>
#include <cstdlib>
#include <cmath>
#include <cstring>
static PADIVPSurface *box(float a,float b,float c){
    PADIVPVector points[8];int n=8;
    for(int i=0;i<8;i++)points[i]={(i&1)?a:-a,(i&2)?b:-b,(i&4)?c:-c};
    return PADIVPBuild(points,8,&n,1);
}
static void check(int r){if(!r) std::abort();}
int main(){
    puts("case,step,px,py,pz,vx,vy,vz,wx,wy,wz,qx,qy,qz,qw,sleep,contacts");
    for(int kind=0;kind<=15;++kind){
        auto *s=PADIVPCreate({0,0,-800},.015f);
        PADIVPBody b{};b.mass=12;b.inertia={.33f,.33f,.33f};b.pose.rotation.w=1;
        b.gravity=b.collision=1;
        auto *shape=box(8,8,8);
        auto *world=box(2000,2000,kind==3||kind==4?500.f:8.f);
        if((kind>=2 && kind<=4) || kind>=12){
            if (kind>=12) check(PADIVPSetSurface(s,1,0,kind==12?0.f:kind==13?.9f:.5f,.5f));
            auto ground=b;ground.immovable=1;
            ground.pose.origin.z=(kind==3||kind==4)?-660:-8;
            check(PADIVPAdd(s,0,world,&ground));
            if(kind==3 || kind==4)check(PADIVPWater(s,-160,1000,.01f));
        }
        switch(kind){
          case 0: b.gravity=0;b.pose.origin={1,2,3};b.pose.velocity.x=100;b.pose.spin.z=90;break;
          case 1: b.gravity=0;b.drag=1;b.pose.velocity.x=1000;b.pose.spin.z=90;break;
          case 2: b.drag=1;b.pose.origin.z=96;break;
          case 3: case 4: b.drag=1;b.pose.origin.z=-240;break;
          case 5: b.linearDrag=2;b.angularDrag=3;b.pose.velocity={50,12,-50};b.pose.spin={20,45,-8};break;
          case 6: b.gravity=0;b.linearDrag=25;b.angularDrag=35;b.pose.velocity.x=320;b.pose.spin.z=100;break;
          case 7: b.gravity=0;b.inertia={2,5,4};b.pose.spin={60,90,42};b.center={3,1,4};break;
          case 8: b.gravity=0;b.pose.velocity={150000,0,0};b.pose.spin={0,0,12000};break;
          case 9: b.drag=1;b.pose.velocity={60,40,0};break;
          case 10: b.gravity=0;b.drag=1;b.pose.spin={20,40,-30};b.pose.velocity={200,75,30};PADIVPFreeSurface(shape);shape=box(12,4,20);break;
          case 11: b.gravity=0;b.pose.velocity={0,0,0};b.pose.spin={0,0,0};break;
          case 12: case 13: b.pose.origin.z=48;b.pose.velocity={120,45,0};break;
          case 14: b.pose.origin.z=40;b.pose.spin={0,135,0};break;
          case 15: b.pose.origin.z=9;b.pose.velocity={180,0,0};break;
        }
        check(PADIVPAdd(s,1,shape,&b));
        if(kind==4) check(PADIVPSetBuoyancy(s,1,0));
        for(int i=1;i<=160;++i){
            PADIVPPose x{};check(PADIVPAdvance(s,&x,1));
            auto q=x.rotation;
            printf("%d,%d,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%.9g,%d,%d\n",kind,i,x.origin.x,x.origin.y,x.origin.z,x.velocity.x,x.velocity.y,x.velocity.z,x.spin.x,x.spin.y,x.spin.z,q.x,q.y,q.z,q.w,x.sleeping,PADIVPContacts(s,nullptr,0));
        }
        PADIVPDestroy(s);PADIVPFreeSurface(shape);PADIVPFreeSurface(world);
    }
}
